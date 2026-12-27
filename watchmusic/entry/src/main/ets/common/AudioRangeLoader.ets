import { media } from '@kit.MediaKit';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { StreamRequest } from '../sources/MusicSourceProvider';

const BLOCK: number = 256 * 1024;

class Handle {
  request: media.MediaSourceLoadingRequest;
  job: http.HttpRequest | null = null;
  generation: number = 0;
  private waitTimer: number = -1;
  private wake: (() => void) | null = null;

  waitForSpace(delay: number): Promise<void> {
    return new Promise<void>((resolve): void => {
      this.wake = resolve;
      this.waitTimer = setTimeout((): void => {
        this.waitTimer = -1;
        this.wake = null;
        resolve();
      }, delay);
    });
  }
  constructor(request: media.MediaSourceLoadingRequest) { this.request = request; }
  cancel(): void {
    this.generation++;
    if (this.waitTimer >= 0) { clearTimeout(this.waitTimer); this.waitTimer = -1; }
    const wake = this.wake;
    this.wake = null;
    if (wake !== null) { wake(); }
    const job = this.job;
    this.job = null;
    if (job !== null) { job.destroy(); }
  }
}

// Use the app's authenticated network path. Never follow a URL supplied by a decoder.
export class AudioRangeLoader implements media.MediaSourceLoader {
  private handles: Map<number, Handle> = new Map();
  private next: number = 0;
  private closed: boolean = false;
  private source: StreamRequest;
  private size: number = -1;
  private reported: boolean = false;
  failure: string = '';
  private bytes: number = 0;
  private requestCount: number = 0;
  private blocked: number = 0;
  private lastResult: number = 0;
  private phase: string = 'idle';
  private lastActivity: number = Date.now();

  diagnostic(): string {
    return 'phase=' + this.phase + ' bytes=' + this.bytes + ' requests=' + this.requestCount +
      ' blocked=' + this.blocked + ' result=' + this.lastResult +
      ' idleMs=' + (Date.now() - this.lastActivity);
  }

  private canTimeout: () => boolean;

  constructor(source: StreamRequest, canTimeout: () => boolean = (): boolean => true) {
    this.source = source;
    this.canTimeout = canTimeout;
  }

  open: media.SourceOpenCallback = (request: media.MediaSourceLoadingRequest): number => {
    if (this.closed || this.handles.size >= 6 || request.url !== this.source.url) { return -1; }
    this.next++;
    this.handles.set(this.next, new Handle(request));
    return this.next;
  };

  close: media.SourceCloseCallback = (id: number): void => {
    const handle = this.handles.get(id);
    this.handles.delete(id);
    if (handle) { handle.cancel(); }
  };

  dispose(): void {
    this.closed = true;
    this.handles.forEach((handle: Handle): void => { handle.cancel(); });
    this.handles.clear();
  }

  read: media.SourceReadCallback = (id: number, offset: number, length: number): void => {
    const h = this.handles.get(id);
    if (!h) { return; }
    hilog.info(0x0001, 'Watch6Bridge', 'range read id=%{public}d offset=%{public}d length=%{public}d', id, offset, length);
    this.phase = 'read';
    this.lastActivity = Date.now();
    h.cancel();
    const gen = h.generation;
    this.pump(h, id, gen, offset, length).catch((e: BusinessError): void => {
      if (h.generation !== gen) { return; }
      if (!this.failure) { this.failure = '音频请求失败 ' + (e.code ?? 0); }
      hilog.warn(0x0001, 'Watch6Bridge', 'range failed %{public}s', this.failure);
      try { h.request.finishLoading(id, media.LoadingRequestError.LOADING_ERROR_NO_RESOURCE); } catch (_) {}
    });
  };

  private async pump(h: Handle, id: number, gen: number, start: number, length: number): Promise<void> {
    let pos = start;
    const limit = length < 0 ? Number.MAX_SAFE_INTEGER : start + length;
    let first = true;
    while (pos < limit && (this.size < 0 || pos < this.size)) {
      const end = Math.min(limit, pos + BLOCK, this.size < 0 ? limit : this.size) - 1;
      const headers: Record<string, string> = {};
      for (const key of Object.keys(this.source.headers)) { headers[key] = this.source.headers[key]; }
      headers['Range'] = 'bytes=' + pos + '-' + end;
      headers['Accept-Encoding'] = 'identity';
      const job = http.createHttp();
      h.job = job;
      this.requestCount++;
      this.phase = 'http';
      this.lastActivity = Date.now();
      let response: http.HttpResponse;
      try {
        response = await job.request(this.source.url, {
          method: http.RequestMethod.GET, header: headers, maxRedirects: 0,
          usingProxy: !this.source.url.startsWith('http://'), usingCache: false,
          expectDataType: http.HttpDataType.ARRAY_BUFFER, maxLimit: BLOCK * 2,
          connectTimeout: 8000, readTimeout: 15000
        });
      } finally {
        if (h.job === job) { h.job = null; job.destroy(); }
      }
      if (h.generation !== gen) { return; }
      const fields = response.header as Record<string, string>;
      const normalized: Record<string, string> = {};
      for (const key of Object.keys(fields)) { normalized[key.toLowerCase()] = String(fields[key]); }
      const range = (normalized['content-range'] ?? '').match(/^bytes (\d+)-(\d+)\/(\d+)$/i);
      const data = response.result as ArrayBuffer;
      const type = normalized['content-type'] ?? 'application/octet-stream';
      if (response.responseCode !== 206 || !range || Number(range[1]) !== pos ||
        Number(range[2]) > end || Number(range[2]) !== pos + data.byteLength - 1 ||
        Number(range[3]) <= Number(range[2]) || !data.byteLength || /json|text\//i.test(type)) {
        this.failure = '音频分段异常 HTTP ' + response.responseCode;
        throw new Error('Invalid media range');
      }
      this.size = Number(range[3]);
      if (first) {
        first = false;
        const last = Math.min(limit, this.size) - 1;
        const meta: Record<string, string> = {};
        meta['Content-Type'] = type;
        meta['Accept-Ranges'] = 'bytes';
        meta['Content-Length'] = String(last - pos + 1);
        meta['Content-Range'] = 'bytes ' + pos + '-' + last + '/' + this.size;
        h.request.respondHeader(id, meta);
      }
      this.phase = 'deliver';
      this.lastActivity = Date.now();
      let sent = 0;
      let remaining: ArrayBuffer = data;
      let delay: number = 200;
      let fullMs: number = 0;
      while (sent < data.byteLength) {
        if (h.generation !== gen) { return; }
        const count = h.request.respondData(id, pos, remaining);
        this.lastResult = count;
        this.lastActivity = Date.now();
        if (count === -2) { this.phase = 'unneeded'; return; }
        if (count === -3) {
          this.blocked++;
          this.phase = 'full';
          if (this.blocked === 1) {
            hilog.info(0x0001, 'Watch6Bridge', 'range waiting for buffer');
          }
          // 只累计连续主动播放时的等待，暂停或断网不消耗超时预算。
          if (!this.canTimeout()) { fullMs = 0; }
          if (fullMs >= 60000) {
            this.failure = '播放缓冲区持续满，请重试';
            throw new Error('Media buffer timeout');
          }
          await h.waitForSpace(delay);
          if (h.generation !== gen) { return; }
          fullMs = this.canTimeout() ? fullMs + delay : 0;
          delay = Math.min(1000, delay * 2);
          continue;
        }
        if (count <= 0 || count > data.byteLength - sent) { throw new Error('Media buffer rejected'); }
        if (!this.reported) {
          hilog.info(0x0001, 'Watch6Bridge', 'range first bytes accepted');
          this.reported = true;
        }
        this.bytes += count;
        sent += count;
        fullMs = 0;
        delay = 200;
        if (sent < data.byteLength) { remaining = data.slice(sent); }
        pos += count;
      }
    }
    if (h.generation === gen) {
      this.phase = 'eof';
      this.lastActivity = Date.now();
      hilog.info(0x0001, 'Watch6Bridge', 'range finished id=%{public}d offset=%{public}d size=%{public}d', id, pos, this.size);
      h.request.finishLoading(id, media.LoadingRequestError.LOADING_ERROR_SUCCESS);
    }
  }
}
