'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');

test('only a human click sends initial selection, tags and front cover', async () => {
  const script = fs.readFileSync(path.join(__dirname, 'MusicCardX-Foobar-Panel.js'), 'utf8');
  const exe = 'C:\\可用目录\\MusicCardXBridge.exe';
  const runs = [], drafts = new Map(), folders = new Set();
  let picked = null, popup = null;
  const shell = {ExpandEnvironmentStrings: () => 'C:\\Profile\\Local',
    Run(cmd, show, wait) {runs.push({cmd,show,wait});}};
  const files = {
    FolderExists(dir) { return folders.has(dir); },
    FileExists(file) {return file === exe || drafts.has(file);},
    DeleteFile(file) {drafts.delete(file);},
    GetParentFolderName(dir) {return dir.substring(0,dir.lastIndexOf('\\'));},
    CreateFolder(dir) {folders.add(dir);},
  };
  const sandbox = {
    console,
    ActiveXObject: function (kind) {return kind === 'WScript.Shell' ? shell : files;},
    fb: {TitleFormat(expr) { return {EvalWithMetadb(h) {picked = h; return h.data[expr.slice(10,-5)] || '';}}; },
      GetFocusItem() {throw Error('should pick selection first');},
      GetNowPlaying() {throw Error('should pick selection first');},
      ShowPopupMessage(text) {popup = text;}},
    plman: {ActivePlaylist: 0, PlaylistCount: 1, GetPlaylistSelectedItems() {
      return {Count:1,0:{data:{title:'会飞的猫',artist:'test name & more','unsynced lyrics':'one\ntwo'}}};
    }},
    gdi: {Font() {return {};}},
    window: {
      ID: 13, Width: 230, Height: 48,
      Repaint() {}, GetProperty() {return exe;},
      SetInterval() {return 9;}, ClearInterval() {},
    },
    utils: {
      async GetAlbumArtAsyncV2(id, handle, art, need_stub) {
        assert.equal(id,13); assert.equal(art,0); assert.equal(need_stub,false);
        assert.equal(handle.data.title,'会飞的猫');
        return {image:{Width:100,Height:100,SaveAs(file, mime) {drafts.set(file,mime);return true;}}};
      },
      WriteTextFile(file, contents, bom) {assert.equal(bom,false);drafts.set(file,contents);return true;},
    }
  };
  const context = vm.createContext(sandbox);
  vm.runInContext(script, context);
  assert.deepEqual(runs, []);
  context.on_mouse_lbtn_up(-5, 0);
  assert.deepEqual(runs, []);
  context.on_mouse_lbtn_up(2, 2);
  await new Promise(setImmediate);
  assert.equal(popup, null);
  assert.equal(runs.length, 1);
  const request = runs[0].cmd.match(/^"C:\\可用目录\\MusicCardXBridge\.exe" --send ([0-9a-f]{32})$/)[1];
  assert.equal(runs[0].wait,false);
  const packet = JSON.parse([...drafts].find(([name]) => name.endsWith('.json'))[1]);
  assert.equal(packet.request,request);
  assert.equal(packet.fields.title,'会飞的猫');
  assert.equal(packet.fields.artist,'test name & more');
  assert.equal(packet.lyrics,'one\ntwo');
  assert.equal(packet.cover,true);
  assert.equal(packet.event,'selection');
  assert.ok(picked);
});
