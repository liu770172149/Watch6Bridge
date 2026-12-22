import { MusicSourceProvider, MusicSourceType, StreamOptions, StreamRequest, normalizeServer } from '../MusicSourceProvider';

export class JellyfinStreamProvider implements MusicSourceProvider {
  readonly type: MusicSourceType = MusicSourceType.JELLYFIN;
  stream(options: StreamOptions, authHeader: string): StreamRequest {
    const base: string = normalizeServer(options.serverUrl);
    if (options.trackId.length === 0 || authHeader.length === 0) {
      throw new Error('Missing playback session');
    }
    const rate: number = Number.isFinite(options.bitrate) && options.bitrate > 0 ?
      Math.round(options.bitrate) : 128000;
    let query: string = 'container=mp3&audioCodec=mp3&maxStreamingBitrate=' + rate;
    if (options.codec === 'aac') {
      query = 'container=aac&audioCodec=aac&transcodingContainer=aac&maxStreamingBitrate=' + rate;
    } else if (options.codec === 'raw') {
      query = 'container=flac%2Cmp3%2Cm4a%2Caac&maxStreamingBitrate=99999999';
    }
    const offset: number = options.serverOffset && Number.isFinite(options.resumeMs) && options.resumeMs > 0 ?
      Math.round(options.resumeMs) : 0;
    if (offset > 0) { query += '&StartTimeTicks=' + (offset * 10000); }
    return {
      url: base + '/Audio/' + encodeURIComponent(options.trackId) + '/universal?' + query,
      headers: { 'Authorization': authHeader },
      offsetMs: offset
    };
  }
}
