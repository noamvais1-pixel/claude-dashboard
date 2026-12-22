'use strict';
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('api', {
  onState: (f) => ipcRenderer.on('state', (_e, s) => f(s)),
  onView: (f) => ipcRenderer.on('view', (_e, v) => f(v)),
  onCollapse: (f) => ipcRenderer.on('collapse', () => f()),
  onGrowLeft: (f) => ipcRenderer.on('grow-left', (_e, v) => f(v)),
  resize: (width, height, expanded) => ipcRenderer.send('resize', { width, height, expanded }),
  dragStart: () => ipcRenderer.send('drag-start'),
  dragEnd: () => ipcRenderer.invoke('drag-end'),
  send: (id, text) => ipcRenderer.send('send', id, text),
  jump: (id) => ipcRenderer.send('jump', id),
  openCard: (id) => ipcRenderer.send('open-card', id),
  pin: (id) => ipcRenderer.send('pin', id),
  newSession: (folder) => ipcRenderer.send('new-session', folder),
  chooseFolder: () => ipcRenderer.send('choose-folder'),
  menu: () => ipcRenderer.send('menu'),
});
