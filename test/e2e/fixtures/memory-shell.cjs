// Run in a separate process, not a second window of the loaded player.
const { app, BrowserWindow } = require('electron');

let win;
app.whenReady().then(() => {
  win = new BrowserWindow({
    width: 1200, height: 800, frame: false,
    webPreferences: { sandbox: true, spellcheck: false },
  });
  return win.loadURL('about:blank');
});
