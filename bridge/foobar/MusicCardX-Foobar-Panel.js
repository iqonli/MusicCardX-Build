// ==PREPROCESSOR==
// @name "MusicCardX Foobar 发送"
// @author "IQ Online Studio"
// @version "1.0.0"
// ==/PREPROCESSOR==
// Spider Monkey Panel 1.6.1. See BRIDGE.md for JSplitter compatibility status.
'use strict';

const shell = new ActiveXObject('WScript.Shell');
const fs = new ActiveXObject('Scripting.FileSystemObject');
const root = shell.ExpandEnvironmentStrings('%LOCALAPPDATA%') +
  '\\IQ Online Studio\\MusicCardX\\FoobarBridgeV1';
const exeProperty = 'MusicCardX bridge.exe path';
const fieldNames = ['title','artist','album artist','album','date','discnumber','totaldiscs','tracknumber','totaltracks'];
const format = new Map([...fieldNames, 'lyrics', 'unsynced lyrics', 'synced lyrics']
  .map(tag => [tag, fb.TitleFormat('$meta_sep(' + tag + ', / )')]));
const font = gdi.Font('Segoe UI', 15, 0);
let text = '发送到 MusicCardX';
let busy = false;
let timer = null;

function label(message) {
  text = message;
  window.Repaint();
}
function ensureFolder(folder) {
  if (fs.FolderExists(folder)) return;
  const parent = fs.GetParentFolderName(folder);
  if (parent && parent !== folder) ensureFolder(parent);
  if (!fs.FolderExists(folder)) fs.CreateFolder(folder);
}
function localExecutable(path) {
  path = String(path || '').trim();
  // WScript expands %ENV% substitutions itself. No substitutions, quoting or
  // metadata are allowed in this command line; only the configured binary.
  if (!/^[A-Za-z]:\\(?:[^\\/:"*?<>|%\x00-\x1f]+\\)*MusicCardXBridge\.exe$/i.test(path) ||
      path.split('\\').some(part => part === '.' || part === '..') ||
      !fs.FileExists(path)) throw new Error('请配置本机的 MusicCardXBridge.exe 完整路径。');
  return path;
}
function trackToSend() {
  const playlist = plman.ActivePlaylist;
  if (playlist >= 0 && playlist < plman.PlaylistCount) {
    const picked = plman.GetPlaylistSelectedItems(playlist);
    if (picked && picked.Count) return {handle: picked[0], event: 'selection'};
  }
  const focused = fb.GetFocusItem();
  if (focused) return {handle: focused, event: 'selection'};
  const playing = fb.GetNowPlaying();
  if (playing) return {handle: playing, event: 'playback'};
  throw new Error('没有选中或正在播放的歌曲。');
}
function safeText(s, limit) {
  return String(s || '').replace(/\u0000/g, '').slice(0, limit)
    .replace(/[\uD800-\uDBFF]$/, '').trim();
}
function requestId() {
  const part = n => ('00000000' + n.toString(16)).slice(-8);
  return part(Date.now() >>> 0) + Array.from({length: 3}, () => part(Math.floor(Math.random() * 0x100000000))).join('');
}
function receipt(id) {
  let tries = 0;
  timer = window.SetInterval(() => {
    const path = root + '\\receipts\\' + id + '.txt';
    const value = fs.FileExists(path) ? String(utils.ReadTextFile(path)).trim() : '';
    if (value) {
      window.ClearInterval(timer); timer = null; busy = false;
      const messages = {
        applied: '已送达并应用；点击发送下一首', declined: 'MusicCardX 已取消；可重新发送',
        rejected: 'MusicCardX 拒绝了无效数据', 'queue-full': '待收件太多，请先打开 MusicCardX',
        'invalid-metadata': '元数据无效或太大', 'invalid-cover': '封面无效或太大',
        'io-error': '无法写入本机收件箱',
      };
      label(messages[value] || '本机桥返回失败');
    } else if (++tries >= 80) {
      window.ClearInterval(timer); timer = null; busy = false;
      label('等待超时。请打开 MCX、确认导入；若未收到请核对桥路径。');
    }
  }, 500);
}
async function sendTrack() {
  if (busy) return;
  try {
    const exe = localExecutable(window.GetProperty(exeProperty, ''));
    const item = trackToSend();
    busy = true;
    label('正在准备歌曲资料…');
    const id = requestId();
    ensureFolder(root + '\\draft');
    ensureFolder(root + '\\receipts');
    const prefix = root + '\\draft\\' + id;
    const fields = {};
    for (const key of fieldNames) {
      const value = safeText(format.get(key).EvalWithMetadb(item.handle), 4096);
      if (value) fields[key] = value;
    }
    const lyrics = safeText(format.get('synced lyrics').EvalWithMetadb(item.handle) ||
      format.get('unsynced lyrics').EvalWithMetadb(item.handle) ||
      format.get('lyrics').EvalWithMetadb(item.handle), 24576);
    let cover = false;
    try {
      const bitmap = await utils.GetAlbumArtAsyncV2(window.ID, item.handle, 0, false, false);
      let image = bitmap && (bitmap.image || bitmap);
      if (image && image.Width > 0 && image.Height > 0) {
        const factor = Math.min(1, 2048 / Math.max(image.Width, image.Height));
        if (factor < 1) image = image.Resize(Math.max(1, Math.round(image.Width * factor)), Math.max(1, Math.round(image.Height * factor)), 7);
        cover = !!image.SaveAs(prefix + '.png', 'image/png');
      }
    } catch (e) { console.log('MusicCardX cover:', String(e)); }
    if (!cover && fs.FileExists(prefix + '.png')) fs.DeleteFile(prefix + '.png');
    const payload = {v: 1, request: id, source: 'foobar2000', event: item.event, fields, lyrics, cover};
    if (utils.WriteTextFile(prefix + '.json', JSON.stringify(payload), false) === false) {
      throw new Error('写入歌曲资料失败。');
    }
    // Direct invocation of the explicitly configured executable; never cmd.exe.
    shell.Run('"' + exe + '" --send ' + id, 0, false);
    label('已发给本机桥；请在 MusicCardX 确认');
    receipt(id);
  } catch (e) {
    busy = false;
    label('未发送，右键可配置桥');
    fb.ShowPopupMessage(String(e.message || e), 'MusicCardX Windows 桥');
  }
}
function on_paint(gr) {
  gr.FillSolidRect(0, 0, window.Width, window.Height, 0xfff1f5ff);
  gr.GdiDrawText(text, font, 0xff12213a, 10, 0,
    Math.max(1, window.Width - 20), window.Height, 0x25);
}
function on_mouse_lbtn_up(x, y) {
  if (x >= 0 && y >= 0 && x < window.Width && y < window.Height) sendTrack();
}
function on_mouse_rbtn_up(x, y) {
  const menu = window.CreatePopupMenu();
  menu.AppendMenuItem(0, 1, '配置 MusicCardXBridge.exe…');
  if (menu.TrackPopupMenu(x, y) === 1) {
    try {
      const value = utils.InputBox(window.ID, '输入完整本机路径：', 'MusicCardXBridge.exe', window.GetProperty(exeProperty, ''));
      if (value) {
        window.SetProperty(exeProperty, localExecutable(value));
        label('发送到 MusicCardX');
      }
    } catch (e) {
      console.log('MusicCardX settings closed:', String(e));
    }
  }
  return true;
}
function on_script_unload() {
  if (timer !== null) window.ClearInterval(timer);
}
