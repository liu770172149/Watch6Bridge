import { SleepTimer } from './SleepTimer';
/**
 * 全局播放模型（@Observed 单例）。
 * 封装 AVPlayer 生命周期（initialized -> prepare -> prepared -> play），
 * 播放队列 / 顺序·单曲循环·随机三种模式 / 上一首下一首 / 断网自动暂停恢复 /
 * 播放出错自动重试。对外通过 playerModel 单例共享状态，UI 侧用 @State 持有引用观察变化。
 */

import { AudioRangeLoader } from './AudioRangeLoader';
import { media } from '@kit.MediaKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { CtxHolder } from './CtxHolder';
import { SessionService } from './SessionService';
import { PlaybackIntent } from './PlaybackIntent';
import { mediaSeekPosition, preferredDuration, RetryBudget } from './PlaybackTimeline';
import { NetBinder } from './NetBinder';
import { isNextQueuePage, QueuePageCursor } from './QueuePage';
import { boundedPosition } from './QueueState';
import { AppConfig } from './AppConfig';
import { MusicClient, activeSource } from './MusicClient';
import { StreamRequest } from '../sources/MusicSourceProvider';

const TAG: string = 'Watch6Bridge';

interface RawPlayPath {
  path?: string[];
}

export interface TrackInfo {
  id: string;
  occurrence?: string;
  name: string;
  artist: string;
  url: string;
  durationMs: number;
}

export const PLAY_MODES: string[] = ['sequence', 'repeat', 'shuffle'];
export const PLAY_MODE_LABELS: string[] = ['顺序', '单曲', '随机'];

@Observed
export class PlayerModel {
  trackName: string = '';
  artistName: string = '';
  currentId: string = '';
  currentOccurrence: string = '';
  isPlaying: boolean = false;
  errorMsg: string = '';
  positionMs: number = 0;
  durationMs: number = 0;
  mode: string = 'sequence';
  queue: TrackInfo[] = [];
  index: number = -1;
  sleepMode: number = 0;
  private sleep: SleepTimer = new SleepTimer();
  private sleepHandle: number = -1;
  private sleepGeneration: number = 0;
  private bookmarkGeneration: number = 0;
  private sleepFinishing: boolean = false;
  private nextPage: QueuePageCursor | null = null;
  private pageGeneration: number = 0;
  private fetchingNext: boolean = false;
  private loader: AudioRangeLoader | null = null;
  private avPlayer: media.AVPlayer | null = null;
  private resumeQueued: boolean = false;
  private lastCheckpointAt: number = 0;
  private pausingPlayer: media.AVPlayer | null = null;
  private ticker: number = -1;
  private chain: Promise<void> = Promise.resolve();
  private retryBudget: RetryBudget = new RetryBudget();
  private playerEpoch: number = -1;
  private releaseChain: Promise<void> = Promise.resolve();
  private retryTimer: number = -1;
  private intent: PlaybackIntent = new PlaybackIntent();
  private netLostFlag: boolean = false;
  private errored: boolean = false;
  private playerState: media.AVPlayerState = 'idle';
  private resuming: boolean = false;
  private resumeDeadline: number = 0;
  private playAttemptAt: number = 0;
  private lastPos: number = -1;
  private stallCount: number = 0;
  private lastGoodPos: number = 0;
  private playAfterSeekDone: boolean = false;
  private seekTarget: number = -1;
  private timeOffset: number = 0;

  playCatalog(tracks: TrackInfo[], index: number, page: QueuePageCursor | null): void {
    this.requestPlay(tracks, index);
    if (tracks === this.queue && index === this.index) { this.nextPage = page; }
  }

/** 播放入口：把切歌请求串进 Promise 链，保证快速连点时旧播放器一定先释放，不会多首同时播 */
  /**
   * 播放入口：把切歌请求串进 Promise 链，保证快速连点时旧播放器一定先释放，不会多首同时播。
   * resumeFrom > 0 表示断点续播（弱网重试/断网恢复时传入上次播放位置，避免从头播放导致进度与歌词全乱）。
   */
  requestPlay(tracks: TrackInfo[], index: number, resumeFrom: number = -1, automatic: boolean = false, serverOffset: boolean = false,
    useFallbackNetwork: boolean = false): void {
    if (this.sleepFinishing || index < 0 || index >= tracks.length) {
      return;
    }
    const token: string = AppStorage.get<string>('accessToken') ?? '';
    const server: string = AppStorage.get<string>('serverUrl') ?? '';
    const source: string = activeSource();
    if (token.length === 0) { return; }
    if (tracks !== this.queue) { this.nextPage = null; }
    this.invalidatePageFetch();
    this.resumeQueued = false;
    const epoch: number = this.intent.begin();
    this.cancelRetry();
    this.retryBudget.begin(automatic);
    this.queue = tracks;
    this.index = index;
    this.currentId = tracks[index].id;
    this.currentOccurrence = tracks[index].occurrence ?? '';
    this.trackName = tracks[index].name;
    this.artistName = tracks[index].artist;
    this.durationMs = tracks[index].durationMs;
    this.positionMs = resumeFrom > 0 ? resumeFrom : 0;
    this.lastGoodPos = this.positionMs;
    this.errored = false;
    this.isPlaying = false;
    this.netLostFlag = false;
    this.chain = this.chain.then(async (): Promise<void> => {
      if (!this.intent.current(epoch)) { return; }
      await this.releasePlayer();
      SessionService.stop();
      if (this.intent.mayPlay(epoch) && token === AppStorage.get<string>('accessToken') &&
        server === AppStorage.get<string>('serverUrl') && source === activeSource()) {
        await this.doPlay(tracks, index, resumeFrom, epoch, serverOffset, useFallbackNetwork);
      }
    }).catch(async (_error: Error): Promise<void> => {
      if (this.intent.current(epoch)) {
        this.isPlaying = false;
        this.errored = true;
        // 起流时断网可同时触发 onLost 和 setMediaSource 拒绝，保留断点及恢复意图。
        if (!this.netLostFlag && this.retryTimer < 0 && this.intent.wantsPlayback()) {
          this.errorMsg = '播放初始化失败';
          this.intent.pause();
        }
        await this.releasePlayer();
        SessionService.stop();
      }
      hilog.warn(0x0001, TAG, 'play chain error');
    });
  }

  /** 真正执行播放：释放旧实例 -> 创建 AVPlayer -> 注册状态机/错误/进度事件 -> 起进度轮询 -> 起流。
   * 状态机：initialized(设置url后) 必须显式 prepare()；prepared 里取时长并 play；completed 按模式自动连播。
   * 时长兜底：AVPlayer 对 Jellyfin 转码流返回的 duration 不可靠（实测出现过 134217400 的垃圾值），
   * 不合理时改用曲目自带的 durationMs（Jellyfin RunTimeTicks 换算）。 */
  private async doPlay(tracks: TrackInfo[], index: number, resumeFrom: number, epoch: number,
    serverOffset: boolean, useFallbackNetwork: boolean): Promise<void> {
    this.playAttemptAt = Date.now();
    const t0: TrackInfo = tracks[index];
    const token: string = AppStorage.get<string>('accessToken') ?? '';
    if (token.length === 0) { this.errorMsg = '请先登录'; return; }
    const server: string = AppStorage.get<string>('serverUrl') ?? '';
    const source: string = activeSource();
    const client = new MusicClient(server, source);
    client.setToken(token);
    const req: StreamRequest = client.stream({
      serverUrl: server,
      trackId: t0.id,
      bitrate: AppStorage.get<number>('maxBitrate') ?? 128000,
      codec: AppStorage.get<string>('audioCodec') ?? 'mp3',
      resumeMs: resumeFrom,
      serverOffset: serverOffset
    });
    const startTicks: number = req.offsetMs * 10000;
    this.timeOffset = req.offsetMs;
    // 起流前确保已绑定到最优网络（Wi-Fi 优先），避免恢复播放/冷启动路径从未绑网而走蓝牙代理；
    // 传流地址用于判断服务器是否在内网——公网服务器会跳过"带感叹号"的不可用 Wi-Fi
    // 失败重试只走一次选网，避免把刚选的备用网络覆盖回原 Wi-Fi。
    if (useFallbackNetwork) {
      await NetBinder.bindFallback(server);
    } else {
      await NetBinder.bindBest(server);
    }
    if (!this.intent.mayPlay(epoch)) { return; }
    this.errorMsg = '';
    this.errored = false;
    const t: TrackInfo = tracks[index];
    const p: media.AVPlayer = await media.createAVPlayer();
    if (!this.intent.mayPlay(epoch)) { await p.release(); return; }
    this.avPlayer = p;
    this.playerEpoch = epoch;
/** 播放错误处理：断网引起的错误提示等待恢复；偶发网络错误自动重试最多 2 次（间隔 1.5s）；重试耗尽才报最终错误 */
    p.on('error', (error: BusinessError): void => {
      if (this.avPlayer !== p || !this.intent.current(epoch)) { return; }
      hilog.error(0x0001, TAG, 'AVPlayer error code=%{public}d', error.code);
      // 状态操作类错误（如起流窗口内 seek）：非播放故障，忽略以免误触发重试中断播放
      if (error.code === 5400102 && this.playerState === 'playing') { return; }
      if (this.playAfterSeekDone && this.intent.mayPlay(epoch) &&
        (error.code === 5400102 || error.code === 5410002)) {
        this.finishResumeWithoutSeek(p, epoch);
        return;
      }
      this.stopTicker();
      this.isPlaying = false;
      this.errored = true;
      SessionService.updateState(false);
      SessionService.stop();
      if (!this.intent.wantsPlayback()) { return; }
      // token 失效（服务端 401）：重试无意义，提示重新登录并通知首页跳登录页
      if (error.message.indexOf('401') >= 0 || (source === 'audio_station' && error.message.indexOf('403') >= 0)) {
        this.retryBudget.begin(false);
        this.errorMsg = '登录已失效，请重新登录';
        const n: number = AppStorage.get<number>('authExpired') ?? 0;
        AppStorage.setOrCreate('authExpired', n + 1);
        return;
      }
      if (this.netLostFlag) {
        this.errorMsg = '网络断开，恢复后自动继续';
        return;
      }
      // 转码（AAC/m4a）失败时保守重试：每次重试都会在服务端新建一个转码任务，
      // 频繁重试会刷屏且无用——最多 1 次、间隔 4 秒；直出（MP3/原始）保持 2 次 1.5 秒
      const codec: string = AppStorage.get<string>('audioCodec') ?? 'mp3';
      const detail = this.loader?.failure || (error.code === 5411001 ? '主机解析失败 5411001' :
        error.code === 5400106 ? '格式不支持 5400106' : '播放器错误 ' + error.code);
      const isTranscode: boolean = codec === 'aac';
      const maxRetry: number = isTranscode ? 1 : 2;
      const retryDelay: number = isTranscode ? 4000 : 1500;
      if (this.queue.length > 0 && this.index >= 0 && this.retryBudget.consume(maxRetry)) {
        this.errorMsg = detail + ' · 重试中';
        // currentTime 异常时回退到最后有效进度，避免从头播放
        const resumePos: number = this.positionMs > 0 ? this.positionMs :
          (this.lastGoodPos > 0 ? this.lastGoodPos : -1);
        hilog.warn(0x0001, TAG, 'error retry %{public}d from pos=%{public}d (code=%{public}d)',
          this.retryBudget.used(), resumePos, error.code);
        this.cancelRetry();
        this.retryTimer = setTimeout(() => {
          this.retryTimer = -1;
          if (!this.intent.mayPlay(epoch)) { return; }
          this.requestPlay(this.queue, this.index, resumePos, true, false, true);
        }, retryDelay);
      } else {
        this.errorMsg = detail;
        this.intent.pause();
        this.releasePlayer();
      }
    });
    p.on('stateChange', (state: media.AVPlayerState): void => {
      if (this.avPlayer !== p || !this.intent.current(epoch)) { return; }
      if (state === 'paused' && this.playerState === 'paused') { return; }
      this.playerState = state;
      if (state === 'initialized') {
        p.prepare().catch((error: BusinessError): void => {
          if (this.avPlayer !== p || !this.intent.current(epoch)) { return; }
          const code: number = error.code ?? 0;
          hilog.warn(0x0001, TAG, 'prepare failed code=%{public}d', code);
          // Keep the more specific AVPlayer event, its bounded retry, or the network recovery state.
          if (this.errored || this.netLostFlag || !this.intent.wantsPlayback()) { return; }
          this.errorMsg = this.loader?.failure || ('准备播放失败' + (code > 0 ? '（' + code + '）' : ''));
          this.isPlaying = false;
          this.errored = true;
          this.intent.pause();
          this.releasePlayer();
          SessionService.stop();
        });
      } else if (state === 'prepared') {
        // 注意：不要在这里清零 retryCount——prepared 只代表转码任务建立，
        // 之后引擎下载仍可能失败；在此清零会导致"prepared→失败→重试"无限循环、
        // 每次重试都在服务端新建转码任务。改到真正 playing 时清零（见下）
        this.errored = false;
        this.errorMsg = '';
        this.stallCount = 0;
        this.lastPos = -1;
        this.lastGoodPos = resumeFrom > 0 ? resumeFrom : 0;
        const d: number = preferredDuration(p.duration, t.durationMs, this.timeOffset);
        this.durationMs = d;
        SessionService.updateMetadata(this.currentId, this.trackName, this.artistName, this.durationMs);
        // 断点续播：弱网重试/恢复时先 seek 回上次位置，等 seekDone 再 play——
        // play 抢在 seek 生效前会导致网络流从头播放（实测"卡回开头"的根因）
        if (!this.intent.mayPlay(epoch)) { this.isPlaying = false; return; }
        if (startTicks > 0) {
          // StartTimeTicks 兜底：服务端已从断点起流，直接播放，不再 seek
          p.play().catch((): void => { if (this.avPlayer === p && this.intent.current(epoch)) { this.errorMsg = '播放失败'; this.intent.pause(); this.errored = true; this.releasePlayer(); SessionService.stop(); } });
        } else if (resumeFrom > 0) {
          let target: number = resumeFrom;
          if (d > 3000 && target > d - 3000) {
            target = Math.max(0, d - 3000);
          }
          this.playAfterSeekDone = true;
          // seek 期间进度冻结是预期行为（网络流 seek 要重新拉取目标位置之前的数据，
          // 弱网下可能数十秒），看门狗暂停计卡，给 45 秒恢复窗口
          this.resuming = true;
          const resumeStart: number = Date.now();
          this.resumeDeadline = resumeStart + 45000;
          this.seekTarget = target;
          try {
            p.seek(target);
            this.positionMs = target;
          } catch (error) {
            this.finishResumeWithoutSeek(p, epoch);
          }
        } else {
          p.play().catch((): void => { if (this.avPlayer === p && this.intent.current(epoch)) { this.errorMsg = '播放失败'; this.intent.pause(); this.errored = true; this.releasePlayer(); SessionService.stop(); } });
        }
      } else if (state === 'playing') {
        hilog.info(0x0001, TAG, 'AVPlayer playing');
        // 同一次播放的自动重试预算不随 playing 事件重置。
        if (!this.intent.mayPlay(epoch)) {
          if (this.pausingPlayer !== p) { p.pause().catch((): void => {}); }
          return;
        }
        this.isPlaying = true;
        this.startTicker(p, epoch);
        this.startSession(epoch);
        if (this.errorMsg === '缓冲中，等待网络…') {
          this.errorMsg = '';
        }
      } else if (state === 'paused') {
        this.recordPause(p);
      } else if (state === 'completed') {
        if (this.sleep.due(Date.now(), true)) { this.finishSleep(true); return; }
        this.stopTicker();
        this.isPlaying = false;
        this.positionMs = 0;
        this.lastGoodPos = 0;
        this.persistNow();
        SessionService.stop();
        if (this.intent.mayPlay(epoch)) { this.advance(true); }
        if (!this.intent.wantsPlayback()) { this.lastGoodPos = 0; this.releasePlayer(); }
      }
    });
/** seek 完成回调：断点续播等 seek 落位后再开始播放。
    * 校验实际落位：Jellyfin 转码流是不可随机访问的线性流，弱网下 seek 常静默失败被拉回 0，
    * seekDone 照样回调——不校验就会从头播放（"正常播着突然回开头"的根因） */
    p.on('seekDone', (): void => {
      if (this.avPlayer !== p || !this.intent.current(epoch)) { return; }
      if (this.playAfterSeekDone) {
        this.playAfterSeekDone = false;
        this.resuming = false;
        const target: number = this.seekTarget;
        this.seekTarget = -1;
        if (!this.intent.mayPlay(epoch)) { return; }
        const actual: number = p.currentTime;
        hilog.info(0x0001, TAG, 'seekDone target=%{public}d actual=%{public}d', target, actual);
        if (target > 0 && (actual < 0 || Math.abs(actual - target) > 5000) &&
          this.queue.length > 0 && this.index >= 0) {
          // seek 未落位：改用 StartTimeTicks 重建流，让服务端从断点起转码
          hilog.warn(0x0001, TAG, 'seek missed, restart via StartTimeTicks from %{public}d', target);
          if (source === 'jellyfin' && this.retryBudget.consume(2)) {
            this.requestPlay(this.queue, this.index, target, true, true);
            return;
          }
          this.errorMsg = '此音频流不支持断点跳转，将从实际位置播放';
        }
        p.play().catch((): void => { if (this.avPlayer === p && this.intent.current(epoch)) { this.errorMsg = '播放失败'; this.intent.pause(); this.errored = true; this.releasePlayer(); SessionService.stop(); } });
      }
    });
/** 系统每约 100ms 上报一次播放进度；按 500ms 阈值节流后再写入 @Observed 字段，
     * 避免 10Hz 的状态通知触发全 UI 重渲染（手表功耗敏感） */
    p.on('timeUpdate', (t: number): void => {
      if (this.avPlayer !== p || !this.intent.mayPlay(epoch) || !this.isPlaying || this.resuming) { return; }
      const pos: number = t >= 0 ? t + this.timeOffset : t;
      if (pos >= 0 && Math.abs(pos - this.positionMs) >= 500) {
        this.positionMs = pos;
      }
    });
    this.queue = tracks;
    this.index = index;
    this.persistNow();
    this.resuming = false;
    this.trackName = t.name;
    this.artistName = t.artist;
    this.currentId = t.id;
    this.currentOccurrence = t.occurrence ?? '';
    this.positionMs = resumeFrom > 0 ? resumeFrom : 0;
    this.durationMs = 0;
    this.isPlaying = false;
    this.startTicker(p, epoch);
    const ranged = source === 'audio_station' && req.url.includes('method=stream&');
    const src: media.MediaSource = media.createMediaSourceWithUrl(req.url, ranged ? {} : req.headers);
    if (ranged) {
      this.loader = new AudioRangeLoader(req, (): boolean =>
        this.intent.mayPlay(epoch) && this.avPlayer === p && this.playerState !== 'paused');
      src.setMediaResourceLoaderDelegate(this.loader);
    }
    /** 挂接网络断开/恢复回调：断网暂停并提示，恢复后自动续播当前曲目 */
    NetBinder.onLost = (): void => {
      if (!this.intent.lost(epoch)) { return; }
      this.netLostFlag = true;
      this.stopTicker();
      this.cancelRetry();
      if (this.playerState === 'playing') { p.pause().catch((): void => {}); }
      this.isPlaying = false;
      SessionService.stop();
      this.errorMsg = '网络断开，恢复后自动继续';
    };
    NetBinder.onAvailable = (): void => {
      if (!this.intent.available(epoch)) { return; }
      this.netLostFlag = false;
      this.errorMsg = '';
      if (this.queue.length > 0 && this.index >= 0) {
        const pos: number = this.positionMs > 0 ? this.positionMs : this.lastGoodPos;
        this.requestPlay(this.queue, this.index, pos, true);
      }
    };
    await p.setMediaSource(src);
  }

  // 暂停、断网等待、重试等待和播完后都不轮询。
  private startTicker(p: media.AVPlayer, epoch: number): void {
    if (this.ticker >= 0) { return; }
    this.lastPos = -1;
    this.stallCount = 0;
    this.ticker = setInterval(() => {
      if (this.avPlayer !== p || !this.intent.mayPlay(epoch)) { return; }
      // 起播和 seek 使用原有超时；时钟暂不可读时用最后一次已发布进度判断卡顿。
      if (this.resuming && Date.now() > this.resumeDeadline) {
        this.playAttemptAt = Date.now();
        this.finishResumeWithoutSeek(p, epoch);
        return;
      }
      if (!this.isPlaying && !this.errored && !this.resuming &&
        Date.now() - this.playAttemptAt > 45000) {
        this.resuming = false;
        this.playAfterSeekDone = false;
        this.errorMsg = '准备或断点恢复超时，请重试';
        this.intent.pause();
        this.errored = true;
        this.releasePlayer();
        SessionService.stop();
        return;
      }
      if (this.isPlaying && this.trackName.length > 0) {
        const raw: number = p.currentTime;
        const pos: number = raw >= 0 ? raw + this.timeOffset : this.positionMs;
        if (!this.resuming && pos >= 0) {
          this.lastGoodPos = pos;
          // 使用已发布的进度写书签，不让轮询额外触发界面刷新。
          if (Date.now() - this.lastCheckpointAt >= 15000 && pos !== this.lastPos) { this.persistNow(); }
        }
        // 断点续播 seek 进行中：进度冻结是预期行为，看门狗暂停计卡；
        // 超过恢复窗口（45 秒）仍未完成才放弃，让看门狗按连接已死处理
        if (this.resuming) {
          if (Date.now() > this.resumeDeadline) {
            this.resuming = false;
            this.playAfterSeekDone = false;
          }
        } else if (pos === this.lastPos) {
          this.stallCount += 1;
          if (this.stallCount === 3 || this.stallCount === 20) {
            hilog.info(0x0001, TAG, 'stall pos=%{public}d raw=%{public}d event=%{public}d state=%{public}s loader=%{public}s',
              pos, p.currentTime, this.positionMs, this.playerState, this.loader?.diagnostic() ?? 'native');
          }
          // 分级响应：冻结 6 秒先提示缓冲中并继续等待（弱网带宽回升大多能自愈，
          // 重连反而要丢弃全部缓冲且断点越深恢复代价越大）；
          // 冻结超过 40 秒才判定连接已死，走重连断点续播
          if (this.stallCount >= 3 && this.queue.length > 0 && this.index >= 0) {
            if (this.stallCount < 20) {
              if (this.errorMsg.length === 0) {
                this.errorMsg = '缓冲中，等待网络…';
              }
            } else {
              this.stallCount = 0;
              if (this.retryBudget.consume(2)) {
                this.errorMsg = '网络波动，自动重试中…';
                this.requestPlay(this.queue, this.index, this.lastGoodPos, true);
              } else {
                this.errorMsg = '网络持续卡顿，请重试';
                this.intent.pause();
                this.errored = true;
                this.isPlaying = false;
                this.releasePlayer();
                SessionService.stop();
              }
            }
          }
        } else {
          this.stallCount = 0;
          if (this.errorMsg === '缓冲中，等待网络…') {
            this.errorMsg = '';
          }
        }
        this.lastPos = pos;
      }
    }, 2000);
  }

  private stopTicker(): void {
    if (this.ticker >= 0) {
      clearInterval(this.ticker);
      this.ticker = -1;
    }
  }

  private finishResumeWithoutSeek(p: media.AVPlayer, epoch: number): void {
    if (this.avPlayer !== p || !this.intent.mayPlay(epoch)) { return; }
    this.playAfterSeekDone = false;
    this.resuming = false;
    this.seekTarget = -1;
    const actual: number = p.currentTime;
    this.positionMs = actual >= 0 ? actual + this.timeOffset : 0;
    this.lastGoodPos = this.positionMs;
    this.errorMsg = '此音频流不支持断点跳转，将从实际位置播放';
    p.play().catch((): void => {
      if (this.avPlayer === p && this.intent.current(epoch)) {
        this.errorMsg = '播放失败';
        this.intent.pause();
        this.errored = true;
        this.releasePlayer();
        SessionService.stop();
      }
    });
  }

  private cancelRetry(): void {
    if (this.retryTimer >= 0) { clearTimeout(this.retryTimer); this.retryTimer = -1; }
  }

  private startSession(epoch: number): void {
    const ctx = CtxHolder.ctx;
    if (ctx === null || !this.intent.mayPlay(epoch)) { return; }
    SessionService.init(ctx, (): void => { playerModel.resume(); },
      (): void => { playerModel.pauseOnly(); },
      (): void => { playerModel.next(); },
      (): void => { playerModel.prev(); }).then((): void => {
      if (!this.intent.mayPlay(epoch) || !this.isPlaying) { return; }
      SessionService.updateMetadata(this.currentId, this.trackName, this.artistName, this.durationMs);
      SessionService.updateState(true);
    });
  }

/** 立即持久化当前队列与下标：切歌/自动连播/弱网重连时都会走到，保证播放中退出应用也不丢状态。
   * path（浏览路径）保留已持久化的值，由浏览页负责维护。 */
  checkpoint(): void { this.persistNow(); }

  private persistNow(): void {
    if (!this.sleepFinishing) { this.writeBookmark().catch((): void => {}); }
  }

  private async writeBookmark(strict: boolean = false): Promise<void> {
    const generation: number = ++this.bookmarkGeneration;
    this.lastCheckpointAt = Date.now();
    const ctx = CtxHolder.ctx;
    if (ctx === null || this.queue.length === 0 || this.index < 0) { return; }
    const source: string = activeSource();
    const token: string = AppStorage.get<string>('accessToken') ?? '';
    const server: string = AppStorage.get<string>('serverUrl') ?? '';
    const user: string = AppStorage.get<string>('userId') ?? '';
    const queue: TrackInfo[] = this.queue;
    const index: number = this.index;
    const page: QueuePageCursor | null = this.nextPage;
    const positionMs: number = this.resuming ? this.lastGoodPos : this.positionMs;
    let path: string[] = [];
    try {
      const raw: string = await AppConfig.loadPlayState(ctx);
      if (raw.length > 0) { path = (JSON.parse(raw) as RawPlayPath).path ?? []; }
    } catch (error) {}
    if (generation !== this.bookmarkGeneration || source !== activeSource() || token.length === 0 || token !== AppStorage.get<string>('accessToken') ||
      server !== (AppStorage.get<string>('serverUrl') ?? '') || user !== (AppStorage.get<string>('userId') ?? '') ||
      queue !== this.queue || index !== this.index) { return; }
    const st: string = JSON.stringify({ path: path, queue: queue, index: index, positionMs: positionMs, nextPage: page });
    await AppConfig.savePlayState(ctx, st, strict);
  }

  sleepLabel(): string { return this.sleep.label(Date.now()); }

  setSleepTimer(mode: number): void {
    if (this.sleepFinishing) { return; }
    this.clearSleepTimer();
    this.sleep.set(mode, Date.now());
    this.sleepMode = this.sleep.mode;
    if (this.sleepMode <= 0) { return; }
    const generation: number = this.sleepGeneration;
    this.scheduleSleep(generation);
  }

  private scheduleSleep(generation: number): void {
    const delay: number = Math.max(0, this.sleep.deadline - Date.now());
    this.sleepHandle = setTimeout((): void => {
      if (generation !== this.sleepGeneration) { return; }
      this.sleepHandle = -1;
      if (this.sleep.due(Date.now(), false)) { this.finishSleep(false); }
      else { this.scheduleSleep(generation); }
    }, delay);
  }

  private clearSleepTimer(): void {
    this.sleepGeneration += 1;
    if (this.sleepHandle >= 0) { clearTimeout(this.sleepHandle); this.sleepHandle = -1; }
    this.sleep.set(0, 0);
    this.sleepMode = 0;
  }

  private finishSleep(completed: boolean): void {
    if (this.sleepFinishing) { return; }
    this.sleepFinishing = true;
    this.clearSleepTimer();
    const generation: number = this.sleepGeneration;
    this.intent.stop();
    this.cancelRetry();
    this.invalidatePageFetch();
    this.stopTicker();
    const p: media.AVPlayer | null = this.avPlayer;
    if (completed) {
      this.positionMs = 0;
      this.lastGoodPos = 0;
      this.resuming = false;
    } else if (p !== null && !this.resuming && this.playerState !== 'idle' && this.playerState !== 'initialized') {
      const raw: number = p.currentTime;
      if (raw >= 0) { this.positionMs = raw + this.timeOffset; }
    }
    this.isPlaying = false;
    const saved = this.writeBookmark(true);
    const release = this.releasePlayer();
    const session = SessionService.stop();
    this.completeSleep(generation, saved, release, session).catch((): void => {});
  }

  private async completeSleep(generation: number, saved: Promise<void>, release: Promise<void>,
    session: Promise<void>): Promise<void> {
    let savedOk: boolean = true;
    try { await saved; } catch (error) { savedOk = false; }
    try {
      await release;
      await session;
      if (generation !== this.sleepGeneration) { return; }
      if (!savedOk) { this.errorMsg = '睡眠定时已停止播放，但保存进度失败'; return; }
      const ctx = CtxHolder.ctx;
      if (ctx !== null) { await ctx.terminateSelf(); }
    } catch (error) {
      if (generation === this.sleepGeneration) { this.errorMsg = '睡眠定时已停止播放，退出失败'; }
    } finally {
      this.sleepFinishing = false;
    }
  }

/** 一曲播完自动推进：单曲循环=重播；随机=换随机下标；顺序=到队尾则停（手动切歌允许回卷到头） */
  private advance(auto: boolean): void {
    if (this.queue.length === 0 || this.index < 0) {
      return;
    }
    if (this.mode === 'repeat') {
      this.replay();
      return;
    }
    if (this.mode === 'shuffle') {
      if (this.queue.length === 1) {
        this.replay();
        return;
      }
      let next: number = this.index;
      while (next === this.index) {
        next = Math.floor(Math.random() * this.queue.length);
      }
      this.requestPlay(this.queue, next);
      return;
    }
    const last: number = this.queue.length - 1;
    if (this.index < last) {
      this.requestPlay(this.queue, this.index + 1);
    } else if (this.nextPage !== null && activeSource() === 'audio_station') {
      this.advancePage();
    } else if (!auto) {
      this.requestPlay(this.queue, 0);
    } else { this.intent.pause(); SessionService.stop(); }
  }

/** 重播当前曲目（completed 状态下直接 play() 即从头播放） */
  private replay(): void {
    const p: media.AVPlayer | null = this.avPlayer;
    if (p === null) {
      return;
    }
    this.requestPlay(this.queue, this.index);
  }

/** 下一首：随机模式走随机推进，顺序模式到尾回卷 */
  next(): void {
    if (this.mode === 'shuffle') {
      this.advance(true);
      return;
    }
    if (this.queue.length === 0 || this.index < 0) {
      return;
    }
    if (this.index < this.queue.length - 1) {
      this.requestPlay(this.queue, this.index + 1);
    } else if (this.nextPage !== null && activeSource() === 'audio_station') {
      this.advancePage();
    } else {
      this.requestPlay(this.queue, 0);
    }
  }

  private invalidatePageFetch(): void {
    this.pageGeneration += 1;
    this.fetchingNext = false;
  }

  private samePageRequest(generation: number, token: string, server: string): boolean {
    return generation === this.pageGeneration && activeSource() === 'audio_station' &&
      token === AppStorage.get<string>('accessToken') && server === AppStorage.get<string>('serverUrl');
  }

  private async advancePage(): Promise<void> {
    const start: QueuePageCursor | null = this.nextPage;
    const token: string = AppStorage.get<string>('accessToken') ?? '';
    const server: string = AppStorage.get<string>('serverUrl') ?? '';
    if (this.fetchingNext || start === null || token.length === 0 || server.length === 0) { return; }
    const generation: number = ++this.pageGeneration;
    this.fetchingNext = true;
    try {
      const client = new MusicClient(server, 'audio_station');
      client.setToken(token);
      let id: string = start.id;
      const seen: Set<string> = new Set<string>();
      for (const t of this.queue) { seen.add(t.occurrence ?? t.id); }
      // Lazy-load only at the queue boundary; cap empty/folder-only scans per invocation.
      for (let attempt: number = 0; attempt < 4 && id.length > 0; attempt++) {
        const rows = await client.getItems('', id, start.sortKey, start.ascending);
        if (!this.samePageRequest(generation, token, server)) { return; }
        const tracks: TrackInfo[] = [];
        let marker: string = '';
        for (const row of rows) {
          const key: string = row.occurrence ?? row.id;
          if (row.type === 'Audio' && !seen.has(key)) {
            seen.add(key);
            tracks.push({ id: row.id, occurrence: row.occurrence, name: row.name, artist: row.artistNames, url: '',
              durationMs: Math.round(row.runTimeTicks / 10000) });
          } else if (row.type !== 'Audio' && isNextQueuePage(id, row.id)) {
            marker = row.id;
          }
        }
        if (tracks.length > 0) {
          const cursor: QueuePageCursor | null = marker.length > 0 ?
            { id: marker, sortKey: start.sortKey, ascending: start.ascending } : null;
          // Keep one preceding track so Previous still works across the boundary.
          const prior: TrackInfo = this.queue[this.index];
          tracks.unshift(prior);
          this.playCatalog(tracks, 1, cursor);
          return;
        }
        id = marker;
        this.nextPage = id.length > 0 ? { id: id, sortKey: start.sortKey, ascending: start.ascending } : null;
      }
      if (!this.isPlaying) { this.intent.pause(); SessionService.suspend(); }
      if (this.nextPage !== null) { this.errorMsg = '下一页暂无歌曲，可再点下一首'; }
    } catch (error) {
      if (this.samePageRequest(generation, token, server)) {
        if (!this.isPlaying) { this.intent.pause(); }
        this.errorMsg = '下一页加载失败，可点下一首重试';
      }
    } finally {
      if (generation === this.pageGeneration) { this.fetchingNext = false; }
    }
  }

/** 上一首：播放超过 3 秒时先重播当前（符合常见播控习惯），否则退到上一首（首条回卷到队尾） */
  prev(): void {
    if (this.queue.length === 0 || this.index < 0) {
      return;
    }
    if (this.positionMs > 3000) {
      this.requestPlay(this.queue, this.index);
      return;
    }
    if (this.index > 0) {
      this.requestPlay(this.queue, this.index - 1);
    } else {
      this.requestPlay(this.queue, this.queue.length - 1);
    }
  }

/** 跳转到指定毫秒位置（歌词双击跳转用），同时同步本地进度。
   * 仅在 prepared/playing/paused/completed 状态允许 seek——M4A 转码起流慢，
   * 起流窗口内 seek 会触发 5400102（Operate Not Permit）错误事件并中断播放 */
  seekTo(ms: number): void {
    const p: media.AVPlayer | null = this.avPlayer;
    if (p === null) {
      return;
    }
    const s: media.AVPlayerState = this.playerState;
    if (s !== 'prepared' && s !== 'playing' && s !== 'paused' && s !== 'completed') {
      hilog.warn(0x0001, TAG, 'seekTo ignored in state %{public}s', s);
      return;
    }
    try {
      const target: number = mediaSeekPosition(ms, this.timeOffset, this.durationMs);
      if (target < 0) {
        if (this.timeOffset > 0 && this.intent.wantsPlayback()) { this.requestPlay(this.queue, this.index, ms); }
        return;
      }
      p.seek(target);
      this.positionMs = target + this.timeOffset;
      this.lastGoodPos = this.positionMs;
    } catch (error) {
      hilog.warn(0x0001, TAG, 'seek failed');
    }
  }

/** 循环切换播放模式：顺序 -> 单曲循环 -> 随机 */
  cycleMode(): void {
    this.invalidatePageFetch();
    const i: number = PLAY_MODES.indexOf(this.mode);
    this.mode = PLAY_MODES[(i + 1) % PLAY_MODES.length];
  }

/** 当前模式的展示文案 */
  modeText(): string {
    const i: number = PLAY_MODES.indexOf(this.mode);
    return i >= 0 ? PLAY_MODE_LABELS[i] : '顺序';
  }

/** 冷启动恢复：不回放，仅恢复队列/下标/当前曲目信息，让播放条与列表标记回到上次状态；点播放时由 resume() 发起真正播放 */
  restore(queue: TrackInfo[], index: number, positionMs: number = 0, page: QueuePageCursor | null = null): void {
    if (queue.length === 0 || index < 0 || index >= queue.length) {
      return;
    }
    if (this.queue.length > 0 || this.intent.wantsPlayback()) { return; }
    this.queue = queue;
    this.index = index;
    this.nextPage = page;
    const t: TrackInfo = queue[index];
    this.trackName = t.name;
    this.artistName = t.artist;
    this.currentId = t.id;
    this.currentOccurrence = t.occurrence ?? '';
    this.durationMs = t.durationMs;
    this.positionMs = boundedPosition(positionMs, t.durationMs);
    this.lastGoodPos = this.positionMs;
  }

/** 继续播放：播放器实例不在（被杀或冷启动恢复态）时，用已持久化的队列重新起播 */
  resume(): void {
    if (this.sleepFinishing) { return; }
    if (this.queue.length === 0 || this.index < 0) { return; }
    const p: media.AVPlayer | null = this.avPlayer;
    if (p !== null && this.pausingPlayer === p) { this.resumeQueued = true; return; }
    this.intent.resume();
    this.netLostFlag = false;
    if (p === null || !this.intent.current(this.playerEpoch) || this.errored || this.playerState === 'completed') {
      // 实例不存在或已处于 error 态（error 态的 AVPlayer 不能复用），重新起流
      if (this.queue.length > 0 && this.index >= 0) {
        this.retryBudget.begin(false);
        this.errored = false;
        const resumePos: number = this.playerState === 'completed' ? -1 : (this.lastGoodPos > 0 ? this.lastGoodPos : -1);
        this.requestPlay(this.queue, this.index, resumePos);
      }
      return;
    }
    if (!this.isPlaying && (this.playerState === 'paused' || this.playerState === 'prepared')) {
      const epoch: number = this.playerEpoch;
      this.playAttemptAt = Date.now();
      this.startTicker(p, epoch);
      p.play().catch((): void => {
        if (this.avPlayer === p && this.intent.mayPlay(epoch) && !this.isPlaying) {
          this.stopTicker();
          this.intent.pause();
          this.errorMsg = '继续播放失败';
        }
      });
    }
  }

/** 仅暂停（系统播控/断网时调用），同步播控中心状态 */
  pauseOnly(): void {
    this.invalidatePageFetch();
    const p: media.AVPlayer | null = this.avPlayer;
    this.resumeQueued = false;
    if (p !== null && this.pausingPlayer === p) { return; }
    this.intent.pause();
    this.netLostFlag = false;
    this.cancelRetry();
    if (p !== null && this.playerState === 'playing' && !this.resuming && this.intent.current(this.playerEpoch)) {
      this.pausingPlayer = p;
      this.pauseActivePlayer(p, this.playerEpoch);
      return;
    }
    if (this.resuming || p === null || !this.intent.current(this.playerEpoch) ||
      (this.playerState !== 'playing' && this.playerState !== 'paused')) {
      this.intent.stop();
      this.errored = true;
      this.releasePlayer();
    }
    this.isPlaying = false;
    this.persistNow();
    SessionService.suspend();
  }

  private recordPause(p: media.AVPlayer): void {
    this.stopTicker();
    this.isPlaying = false;
    const raw: number = p.currentTime;
    if (raw >= 0 && !this.resuming) {
      this.positionMs = raw + this.timeOffset;
      this.lastGoodPos = this.positionMs;
    }
    this.persistNow();
    SessionService.suspend();
  }

  private async pauseActivePlayer(p: media.AVPlayer, epoch: number): Promise<void> {
    try {
      await p.pause();
      if (this.avPlayer === p && this.intent.current(epoch)) {
        if (this.playerState === 'playing') {
          this.playerState = 'paused';
          this.recordPause(p);
        }
        if (this.errorMsg === '暂停失败，请重试') { this.errorMsg = ''; }
      }
    } catch (error) {
      if (this.avPlayer === p && this.intent.current(epoch) && this.playerState === 'playing' && !this.errored) {
        this.intent.resume();
        this.isPlaying = true;
        this.errorMsg = '暂停失败，请重试';
      }
    } finally {
      if (this.pausingPlayer === p) {
        this.pausingPlayer = null;
        const resume: boolean = this.resumeQueued;
        this.resumeQueued = false;
        if (resume && this.avPlayer === p && this.intent.current(epoch)) { this.resume(); }
      }
    }
  }

  /** 播放/暂停切换（UI 按钮用） */
  toggle(): void {
    if (this.intent.wantsPlayback()) {
      this.pauseOnly();
    } else {
      this.resume();
    }
  }

/** 停止并清空整个播放状态（队列、进度、曲目信息） */
  async stop(): Promise<void> {
    this.clearSleepTimer();
    this.invalidatePageFetch();
    this.nextPage = null;
    this.resumeQueued = false;
    this.intent.stop();
    this.cancelRetry();
    this.netLostFlag = false;
    this.retryBudget.begin(false);
    this.lastGoodPos = 0;
    NetBinder.onLost = (): void => {};
    NetBinder.onAvailable = (): void => {};
    const release = this.releasePlayer();
    SessionService.stop();
    this.trackName = '';
    this.artistName = '';
    this.currentId = '';
    this.currentOccurrence = '';
    this.isPlaying = false;
    this.errorMsg = '';
    this.positionMs = 0;
    this.durationMs = 0;
    this.queue = [];
    this.index = -1;
    await release;
    await this.chain;
    await this.releaseChain;
  }

/** 释放播放器：先清进度轮询，再 release AVPlayer 实例，异常静默（释放失败不影响后续播放） */
  private async releasePlayer(): Promise<void> {
    this.loader?.dispose();
    this.loader = null;
    this.stopTicker();
    const p: media.AVPlayer | null = this.avPlayer;
    this.avPlayer = null;
    this.pausingPlayer = null;
    this.playerEpoch = -1;
    this.playerState = 'idle';
    this.playAfterSeekDone = false;
    this.seekTarget = -1;
    this.resuming = false;
    if (p !== null) {
      this.releaseChain = this.releaseChain.then(async (): Promise<void> => {
        try { await p.release(); } catch (error) { hilog.warn(0x0001, TAG, 'release player failed'); }
      });
    }
    await this.releaseChain;
  }
}

export const playerModel: PlayerModel = new PlayerModel();
