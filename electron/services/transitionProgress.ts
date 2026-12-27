// SPDX-License-Identifier: GPL-3.0-only
import { app, BrowserWindow } from 'electron';
import type { TransitionPhase } from './windowsTransition';

const stages = {
  backup: ['正在备份原有数据', 'Backing up your data'],
  accounts: ['正在检查账户和插件', 'Checking accounts and plugins'],
  install: ['正在安装原生版', 'Installing the native player'],
  verify: ['正在校验安装文件', 'Verifying installed files'],
  import: ['正在迁移曲库和设置', 'Importing your library and settings'],
  launch: ['正在启动播放器', 'Starting the player'],
} satisfies Record<TransitionPhase, string[]>;

export class TransitionProgress {
  private window?: BrowserWindow;

  async show(phase: TransitionPhase): Promise<void> {
    // Subsequent shortcut launches should open WinUI directly.
    if (!this.window && phase !== 'backup') return;
    const en = !app.getLocale().startsWith('zh');
    const step = Object.keys(stages).indexOf(phase) + 1;
    const total = Object.keys(stages).length;
    const message = stages[phase][en ? 1 : 0];
    const win = this.window ??= new BrowserWindow({
      width: 406, height: 148, useContentSize: true, resizable: false, maximizable: false,
      autoHideMenuBar: true, title: 'LyricsAdapter', backgroundColor: '#19191d', show: false,
      webPreferences: { sandbox: true, contextIsolation: true, nodeIntegration: false },
    });
    const html = `<!doctype html><html lang="${en ? 'en' : 'zh-CN'}">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
      <title>LyricsAdapter</title><style>
      body{background:#19191d;color:#fafafa;font:14px system-ui;margin:24px}
      strong{font-size:18px}span{float:right;color:#aaa}progress{display:block;width:100%;height:9px;margin:16px 0;accent-color:#fa5275}
      p{color:#ccc;margin:0}</style><span>${step} / ${total}</span><strong>${message}</strong>
      <progress aria-label="${message}" value="${step}" max="${total}"></progress>
      <p>${en ? 'Keep this window open. Your original data will be kept.' : '请保持窗口开启，原有数据会保留。'}</p></html>`;
    await win.loadURL('data:text/html;charset=utf-8,' + encodeURIComponent(html));
    win.setProgressBar(step / total);
    if (!win.isVisible()) {
      win.setClosable(false);
      win.show();
    }
  }

  hide(): void {
    this.window?.setClosable(true);
    this.window?.hide();
  }

  dispose(): void {
    this.window?.destroy();
  }
}
