// system.js — what iOS does to the app or for it (docs/system.md): the `system` global. An operation resolves once
// the app has handled it, and `skyroom openurl`, `background`, `push`… run the same ones.

const perform = (name, args = {}, repeats = false) => new Promise((resolve, reject) => {
  if (typeof args !== 'object') {
    throw new TypeError(`${name} takes an object, not ${internal.formatJSON(args)}`);
  }
  internal.sent(repeats && `system.perform('${name}')`);   // also one that then fails: it may have done a part
  native.system(name, args, (value, error) => error === null ? resolve(value ?? undefined) : reject(new Error(error)));
});
const settled = async (name, args) => {
  const value = await perform(name, args, true);
  await internal.waitForIdle();
  return value;
};

const system = Object.freeze(internal.named(internal.trackAll({
  perform: settled,
  openURL: url => settled('openurl', { url: String(url) }),
  background: () => settled('background'),
  foreground: () => settled('foreground'),
  lock: () => settled('lock'),
  unlock: () => settled('foreground'),
  memoryWarning: () => settled('memory-warning'),
  push: (payload, options = {}) => settled('push', { ...options, payload }),
  notifications: () => perform('notifications'),
  tapNotification: (id, options = {}) => settled('notifications-tap', { ...options, id }),
  deliverNotification: id => settled('notifications-deliver', { id }),
  privacy: (action, service) => perform('privacy', { action, service }),
  setLocation: location => perform('location', location),
  widgets: (options = {}) => perform('widgets', options),
  intents: async () => (await perform('intents')).intents,
  performIntent: (name, parameters = {}) => settled('intent', { name, parameters }),
  intentOptions: async (name, parameter, text, parameters = {}) => (await perform('intent-options', { name, parameter, text, parameters })).options,
  backgroundTasks: async () => (await perform('background-tasks')).tasks,
  runBackgroundTask: (id, { expireAfter } = {}) => settled('background-tasks-run', { id, expireAfter }),
  store: (action, value) => settled('store', { action, value }),
  icloud: (action, value) => settled('icloud', { action, value }),
  addMedia: (...paths) => perform('addmedia', { paths: paths.flat() }, true),
  state: () => perform('state'),
}, 'system'), 'system'));

Object.defineProperty(globalThis, 'system', { value: system, writable: false, enumerable: false, configurable: false });
