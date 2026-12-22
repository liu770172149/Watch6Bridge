import { decodeSavedLogin } from './common/SavedLoginPolicy';
import { isNextQueuePage } from './common/QueuePage';
import { normalizeServer } from './sources/MusicSourceProvider';
import { JellyfinStreamProvider } from './sources/jellyfin/JellyfinStreamProvider';
import { normalizeSynologyServer, apiUrl, discoveryUrl, readApi, DiscoveredApi } from './sources/synology/SynologyApiDiscovery';

import { PlaybackIntent } from './common/PlaybackIntent';

import { sessionHeaders, loginMessage, versionFor, encodeParams, requestParams, expiredCode, errorText, mapItem, pageTarget, nextPageId, mediaRequest, catalogRows, catalogNext, catalogRequest, mapCatalog, PLAYLIST_API, ALBUM_API, ARTIST_API, SONG_API } from './sources/synology/SynologyProtocol';

import { sanitizeQueue, wrapQueue, unwrapQueue } from './common/QueueState';
import { mediaSeekPosition, preferredDuration, retryAllowed, RetryBudget } from './common/PlaybackTimeline';

let passed = 0;
function equal(actual: unknown, expected: unknown): void {
  if (actual !== expected) throw new Error('Assertion failed');
  passed++;
}
function rejects(f: () => unknown): void {
  try { f(); } catch (_) { passed++; return; }
  throw new Error('Expected rejection');
}
const base = 'https://music.example.test';
equal(normalizeServer(base + '/jellyfin/'), base + '/jellyfin');
rejects(() => normalizeServer('http://music.example.test'));
rejects(() => normalizeServer('https://example.test/?x=1'));
rejects(() => normalizeServer('https://example.test/../api'));
rejects(() => normalizeServer('https://example.test/#fragment'));
const provider = new JellyfinStreamProvider();
const options = { serverUrl: base, trackId: 'id/one', bitrate: 128000, codec: 'mp3', resumeMs: 5000, serverOffset: false };
const mp3 = provider.stream(options, 'fixture-header');
equal(mp3.url, base + '/Audio/id%2Fone/universal?container=mp3&audioCodec=mp3&maxStreamingBitrate=128000');
equal(mp3.headers.Authorization, 'fixture-header');
equal(mp3.offsetMs, 0);
equal(mp3.url.includes('fixture-header'), false);
equal(provider.stream({...options, codec: 'aac'}, 'fixture-header').url.includes('transcodingContainer=aac'), true);
equal(provider.stream({...options, codec: 'raw'}, 'fixture-header').url.includes('audioCodec='), false);
const resumed = provider.stream({...options, serverOffset: true}, 'fixture-header');
equal(resumed.url.endsWith('StartTimeTicks=50000000'), true);
equal(resumed.offsetMs, 5000);
rejects(() => provider.stream(options, ''));
const api: DiscoveredApi = { path: 'entry.cgi', minVersion: 1, maxVersion: 7 };
const lan = 'http://192.168.77.8:5000';
equal(normalizeSynologyServer(lan + '/'), lan);
equal(normalizeSynologyServer(base), base);
for (const ip of ['10.0.0.1','172.16.0.1','172.31.255.254','192.168.0.1']) {
  equal(normalizeSynologyServer('http://' + ip), 'http://' + ip);
}
for (const authority of ['172.15.0.1','172.32.0.1','192.169.0.1','127.0.0.1','169.254.1.1','music.example.test',
  '10.1.1.256','10.1.01.1','10.0.1','10.1.1.2:0','10.1.1.2:65536','10.1.1.2@host','10.1.1.2/path',
  '10.1.1.2?x=1','10.1.1.2#x','[::1]','167772161','10.1.1.2%2F','10.1.1.2:80@host']) {
  rejects(() => discoveryUrl('http://' + authority));
}
rejects(() => provider.stream({...options,serverUrl:lan},'fixture'));
equal(discoveryUrl(lan).startsWith(lan + '/webapi/entry.cgi?'),true);
equal(apiUrl(lan,api,6),lan + '/webapi/entry.cgi');
for(const cover of [true,false]) {
  equal(mediaRequest(lan,api,'fixture','test','',true,cover).url.startsWith(lan + '/webapi/'),true);
}
equal(apiUrl(base, api, 6), base + '/webapi/entry.cgi');
equal(discoveryUrl(base).includes('SYNO.AudioStation.Stream'), true);
equal(readApi({ success: true, data: { 'SYNO.API.Auth': api } }, 'SYNO.API.Auth').path, 'entry.cgi');
rejects(() => apiUrl(base, {...api, path: 'https://elsewhere.example.test/entry.cgi'}, 6));
rejects(() => apiUrl(base, {...api, path: '../entry.cgi'}, 6));
rejects(() => apiUrl(base, api, 8));
rejects(() => readApi({ success: false }, 'SYNO.API.Auth'));
const intent = new PlaybackIntent();
const first = intent.begin();
equal(intent.mayPlay(first), true);
equal(intent.lost(first), true);
equal(intent.mayPlay(first), false);
equal(intent.available(first), true);
equal(intent.available(first), false);
intent.pause();
equal(intent.mayPlay(first), false);
equal(intent.lost(first), false);
equal(intent.available(first), false);
intent.resume();
equal(intent.mayPlay(first), true);
const second = intent.begin();
equal(intent.current(first), false);
equal(intent.mayPlay(first), false);
equal(intent.available(first), false);
equal(intent.mayPlay(second), true);
intent.stop();
equal(intent.current(second), false);
equal(intent.mayPlay(second), false);
equal(intent.wantsPlayback(), false);
// Synthetic protocol fixtures only: no live NAS data or credentials.
const folderApi: DiscoveredApi = { path: 'AudioStation/folder.cgi', minVersion: 1, maxVersion: 3 };
equal(versionFor(folderApi, 2), 2);
equal(versionFor(folderApi, 6), 3);
rejects(() => versionFor(folderApi, 0));
rejects(() => versionFor({...folderApi, minVersion: 4}, 3));
equal(encodeParams({ a: 'x&y + z', b: '测试' }), 'a=x%26y%20%2B%20z&b=%E6%B5%8B%E8%AF%95');
equal(requestParams('SYNO.API.Auth', api, 6, 'login', {account: 'fixture'}).account, 'fixture');
equal(requestParams('SYNO.API.Auth', {...api, requestFormat: 'JSON'}, 6, 'login', {account: 'fixture'}).account, '"fixture"');
rejects(() => requestParams('SYNO.API.Auth', api, 6, 'login', {method: 'other'}));
equal(expiredCode(106), true);
equal(expiredCode(107), true);
equal(expiredCode(119), true);
equal(expiredCode(105), false);
equal(errorText(403), 'DSM 需要二次验证，请输入验证码');
equal(mapItem({id:'dir_fixture',title:'Folder',type:'folder'})?.type,'Folder');
const song = mapItem({id:'music_fixture',title:'Track',type:'file',additional:{song_audio:{duration:123},song_tag:{artist:'Artist'}}});
equal(song?.type,'Audio');
equal(song?.runTimeTicks,1230000000);
equal(song?.artistNames,'Artist');
equal(mapItem({id:'music_fixture',type:'file',additional:{song_audio:{duration:-1}}})?.runTimeTicks,0);
equal(mapItem({id:'',type:'file'}),null);
equal(mapItem({id:'as:songs',type:'file'}),null);
equal(mapItem({id:'unknown',type:'unsupported'}),null);
equal(pageTarget('as:folders').offset,0);
equal(pageTarget(nextPageId('dir:synthetic',100)).parent,'dir:synthetic');
equal(pageTarget(nextPageId('dir:synthetic',100)).offset,100);
rejects(() => pageTarget('as:page:-1:dir'));
const streamApi: DiscoveredApi = {path:'AudioStation/stream.cgi',minVersion:1,maxVersion:2};
const raw = mediaRequest(base,streamApi,'music_fixture','fixture-session','',false,false);
equal(raw.url,base+'/webapi/AudioStation/stream.cgi?api=SYNO.AudioStation.Stream&version=2&method=stream&id=music_fixture');
equal(raw.offsetMs,0);
const trans = mediaRequest(base,streamApi,'music_fixture','fixture-session','',true,false);
equal(trans.url.includes('/stream.cgi/0.mp3?'),true);
equal(trans.url.includes('method=transcode'),true);
equal(trans.url.includes('format=mp3'),true);
equal(trans.url.includes('StartTimeTicks'),false);
equal(mediaRequest(base,{...streamApi,path:'AudioStation/cover.cgi'},'music_fixture','fixture-session','',false,true).url.includes('method=getsongcover'),true);
for (const cover of [true,false]) {
  const media = mediaRequest(base,streamApi,'music_fixture','fixture-session','fixture-csrf',false,cover);
  equal(media.url.includes('fixture-session'),false);
  equal(media.url.includes('fixture-csrf'),false);
  equal(media.headers.Cookie,'id=fixture-session');
  equal(media.headers['X-SYNO-TOKEN'],'fixture-csrf');
}
equal(sessionHeaders('sid','')['X-SYNO-TOKEN'],undefined);
rejects(()=>sessionHeaders('sid; other=1',''));
rejects(()=>sessionHeaders('sid','x\r\nTest:1'));
equal(loginMessage(errorText(403)),errorText(403));
equal(loginMessage('已登录，Audio Station 拒绝访问（105）'),'已登录，Audio Station 拒绝访问（105）');
equal(loginMessage('private-fixture').includes('private-fixture'),false);
rejects(() => mediaRequest(base,streamApi,'music_fixture','','',false,false));
rejects(() => mediaRequest(base,{...streamApi,path:'../stream.cgi'},'music_fixture','fixture-session','',false,false));
// Review regression fixtures.
const legacy = JSON.stringify({path:['root'],queue:[{id:'fixture',name:'Track',artist:'Artist',url:'https://example.test/?_sid=synthetic',durationMs:20000}],index:0});
const clean = sanitizeQueue(legacy);
equal(clean.includes('_sid'),false);
equal(JSON.parse(clean).queue[0].url,'');
equal(sanitizeQueue('bad json'),'');
equal(sanitizeQueue(JSON.stringify({path:[],queue:[],index:0})),'');
equal(sanitizeQueue(JSON.stringify({path:[],queue:[{id:42,name:'x',artist:'x'}],index:0})),'');
const wrapped = wrapQueue(base,'user-fixture-a',legacy);
equal(unwrapQueue(base,'user-fixture-a',wrapped),clean);
equal(unwrapQueue(base,'user-fixture-b',wrapped),'');
equal(unwrapQueue('https://other.example.test','user-fixture-a',wrapped),'');
equal(unwrapQueue(base,'user-fixture-a',legacy),'');
equal(wrapQueue(base,'',legacy),'');
equal(mediaSeekPosition(6000,5000,10000),1000);
equal(mediaSeekPosition(4000,5000,10000),-1);
equal(mediaSeekPosition(15000,5000,10000),5000);
equal(mediaSeekPosition(-1,0,10000),-1);
equal(mediaSeekPosition(NaN,0,10000),-1);
equal(preferredDuration(5000,12000,7000),12000);
equal(preferredDuration(5000,0,7000),12000);
equal(preferredDuration(-1,0,0),0);
equal(retryAllowed(1,2),true);
equal(retryAllowed(2,2),false);
equal(mapItem({id:'file_fixture',type:'file',additional:{song_id:'music_fixture'}})?.id,'music_fixture');
equal(mapItem({id:'music_fixture',title:'track'},true)?.type,'Audio');
equal(mapItem({id:'music_fixture',title:'track'},false),null);
equal(catalogRows({items:[{id:'music_fixture'}]},true).length,1);
equal(catalogRows({songs:[]},true).length,0);
rejects(()=>catalogRows({},false));
equal(catalogNext({total:250,offset:100},100,100,100),200);
equal(catalogNext({total:150,offset:100},100,50,100),-1);
equal(catalogNext({},0,100,100),100);
equal(catalogNext({},100,2,100),-1);
equal(catalogNext({total:500},100,0,100),-1);
rejects(()=>catalogNext({offset:0},100,100,100));
rejects(()=>catalogNext({},0,101,100));
rejects(()=>normalizeServer('https://example.test:65536'));
rejects(()=>normalizeServer('https://example.test:0'));
equal(normalizeServer('https://[::1]:5001'),'https://[::1]:5001');
const budget = new RetryBudget();
budget.begin(false);
equal(budget.used(),0);
equal(budget.consume(2),true);
budget.begin(true);
equal(budget.used(),1);
equal(budget.consume(2),true);
budget.begin(true);
equal(budget.consume(2),false);
equal(budget.used(),2);
budget.begin(false);
equal(budget.used(),0);
equal(budget.consume(1),true);
equal(budget.consume(1),false);
const savedFixture = {source:'audio_station',server:base,accessToken:'synthetic-sid',userId:'fixture',
  userName:'Fixture',extra:'synthetic-token'};
const savedRaw = JSON.stringify(savedFixture);
equal(decodeSavedLogin(savedRaw, 'audio_station', base)?.userId, 'fixture');
equal(decodeSavedLogin(savedRaw, 'jellyfin', base), null);
equal(decodeSavedLogin(savedRaw, 'audio_station', base + '/other'), null);
equal(decodeSavedLogin(savedRaw, 'audio_station', 'http://192.168.1.24'), null);
equal(decodeSavedLogin(JSON.stringify({...savedFixture, accessToken: 'invalid;cookie'}), 'audio_station', base), null);
equal(isNextQueuePage('as:songs', nextPageId('as:songs',100)), true);
equal(isNextQueuePage(nextPageId('as:songs',100), nextPageId('as:songs',100)), false);
equal(isNextQueuePage('as:songs', nextPageId('other',100)), false);
equal(isNextQueuePage('as:songs', 'as:page:100:%invalid'), false);
const checkpoint = JSON.stringify({path:[], queue:[{id:'x',name:'n',artist:'a',durationMs:4000}],
  index:0,positionMs:1234,nextPage:{id:nextPageId('as:songs',100),sortKey:'SortName',ascending:true}});
equal(JSON.parse(unwrapQueue(base,'owner',wrapQueue(base,'owner',checkpoint))).positionMs,1234);
equal(JSON.parse(sanitizeQueue(checkpoint)).nextPage.id,nextPageId('as:songs',100));
equal(unwrapQueue(base,'other',wrapQueue(base,'owner',checkpoint)),'');
const playlistList = pageTarget('as:playlists');
const playlistListReq = catalogRequest(playlistList, 100, 'SortName', true);
equal(playlistListReq.api, PLAYLIST_API);
const lists = mapCatalog({ playlists: [{ id: 'personal/甲&乙', name: '收藏单' }], total: 1 }, playlistListReq, playlistList, 100);
equal(lists.items[0].type, 'Folder');
const playlistPage = pageTarget(nextPageId(lists.items[0].id, 100));
const playlistReq = catalogRequest(playlistPage, 100, 'SortName', false);
equal(playlistReq.params['id'], 'personal/甲&乙');
equal(playlistReq.params['offset'], '100');
equal(playlistReq.params['sort_direction'], 'ASC');
equal(playlistReq.method, 'getinfo');
const playlistRows = { playlists: [{ id: 'personal/甲&乙', songs_offset: 100, songs_total: 103,
  additional: { songs: [{ id: 'music_7' }, { id: 'music_2' }] } }] };
const playlistPageResults = mapCatalog(playlistRows, playlistReq, playlistPage, 100);
equal(playlistPageResults.items[0].id, 'music_7');
equal(playlistPageResults.items[1].id, 'music_2');
equal(playlistPageResults.next, 102);
rejects(() => mapCatalog({ playlists: [{ id: 'wrong', songs: [] }] }, playlistReq, playlistPage, 100));
rejects(() => mapCatalog({ playlists: [{ id: 'personal/甲&乙', songs_offset: 0, songs: [{ id: 'music_7' }] }] },
  playlistReq, playlistPage, 100));
const albumPage = pageTarget('as:albums');
const albumReq = catalogRequest(albumPage, 100, 'AlbumArtist', true);
equal(albumReq.api, ALBUM_API);
const albumFolder = mapCatalog({ albums: [{ name: 'A|名', album_artist: 'B%名' }] }, albumReq, albumPage, 100).items[0];
const albumSongs = catalogRequest(pageTarget(albumFolder.id), 100, 'SortName', true);
equal(albumSongs.api, SONG_API);
equal(albumSongs.params['album'], 'A|名');
equal(albumSongs.params['album_artist'], 'B%名');
const artistPage = pageTarget('as:artists');
const artistReq = catalogRequest(artistPage, 100, 'SortName', true);
equal(artistReq.api, ARTIST_API);
const artistFolder = mapCatalog({ artists: [{ name: 'A/B:歌手' }] }, artistReq, artistPage, 100).items[0];
equal(catalogRequest(pageTarget(artistFolder.id), 100, 'SortName', true).params['artist'], 'A/B:歌手');
equal(discoveryUrl(base).includes(PLAYLIST_API), true);
equal(discoveryUrl(base).includes(ALBUM_API), true);
equal(discoveryUrl(base).includes(ARTIST_API), true);

const repeatsPage = { parent: 'as:playlist:user%2Fmix', offset: 0 };
const repeatsRequest = catalogRequest(repeatsPage, 100, 'SortName', true);
const repeats = mapCatalog({ songs: [{ id: 'A' }, { id: 'B' }, { id: 'A' }], total: 3 },
  repeatsRequest, repeatsPage, 100);
equal(repeats.items.map(x => x.id).join(','), 'A,B,A');
equal(repeats.items[0].occurrence, 'as:occ:0:user%2Fmix');
equal(repeats.items[2].occurrence, 'as:occ:2:user%2Fmix');
equal(catalogRequest(pageTarget(nextPageId(repeatsPage.parent, 100)), 100, 'SortName', true).params['id'], 'user/mix');
const p100 = { parent: repeatsPage.parent, offset: 100 };
const page101 = mapCatalog({ songs: [{ id: 'A' }, { id: 'B' }], offset: 100, total: 102 },
  catalogRequest(p100, 100, 'SortName', true), p100, 100);
equal(page101.items[0].occurrence, 'as:occ:100:user%2Fmix');
equal(page101.items[0].id, 'A');
const allSongs = pageTarget('as:songs');
equal(mapCatalog({ songs: [{ id: 'A' }, { id: 'A' }] },
  catalogRequest(allSongs, 100, 'SortName', true), allSongs, 100).items.length, 1);
const storedRepeat = JSON.stringify({ path: [repeatsPage.parent], queue: repeats.items.map(x => ({
  id: x.id, name: x.name, artist: '', durationMs: 10000, occurrence: x.occurrence,
  url: 'https://example.invalid/stream?token=fixture'
})), index: 2, positionMs: 1234 });
const ownedRepeat = wrapQueue(base, 'user', storedRepeat);
const restoredRepeat = JSON.parse(unwrapQueue(base, 'user', ownedRepeat));
equal(restoredRepeat.queue[restoredRepeat.index].occurrence, 'as:occ:2:user%2Fmix');
equal(restoredRepeat.positionMs, 1234);
equal(restoredRepeat.queue[2].url, '');
equal(unwrapQueue(base, 'different-user', ownedRepeat), '');
restoredRepeat.queue[0].occurrence = 'https://example.invalid/?token=fixture';
equal(JSON.parse(sanitizeQueue(JSON.stringify(restoredRepeat))).queue[0].occurrence, undefined);

console.log('Passed ' + passed + ' protocol/lifecycle assertions');
