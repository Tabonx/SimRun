// run.js — what a script has going on: every call of the API that returns a promise (an action, an assertion, a
// snapshot…) is noted in internal.run, the current script's record (context.m sets it around everything it runs), until
// it has finished and the script has looked at its outcome. So an action without `await`, which would silently race with
// the rest of the script, is reported, and a script that runs out of time can say what it was waiting for.

internal.newRun = () => ({ calls: new Set(), warnings: [] });

// A promise that knows whether anyone waits for it: `await`, Promise.all and returning it all go through then().
class Call extends Promise {
  handled = false;
  done = false;
  static get [Symbol.species]() {
    return Promise;
  }
  then(...handlers) {
    this.handled = true;
    this.forget();
    return super.then(...handlers);
  }
  forget() {
    if (this.handled && this.done) {
      this.run.calls.delete(this);
    }
  }
}

// f, noting its calls; `name` says what a call is: a string, or made from the object it is called on.
const tracked = (name, f) => function (...args) {
  const promise = f.apply(this, args);
  if (!(promise instanceof Promise)) {
    return promise;
  }
  const call = new Call((resolve, reject) => promise.then(resolve, reject));
  Object.assign(call, { run: internal.run, what: typeof name === 'string' ? name : name(this), at: internal.scriptFrames(new Error())[0] });
  call.run.calls.add(call);
  const done = () => {
    call.done = true;
    call.forget();
  };
  promise.then(done, done);
  return call;
};
internal.trackAll = (object, name) => {
  for (const key of Object.getOwnPropertyNames(object)) {
    if (typeof object[key] === 'function' && !key.startsWith('_') && key !== 'constructor') {
      object[key] = tracked(typeof name === 'string' ? `${name}.${key}` : self => `${name(self)}.${key}`, object[key]);
    }
  }
  return object;
};

// Tells who guesses at a name, say Playwright's, what to use `instead` or which there are, where `undefined` would only tell
// that it's none.
internal.named = (object, name, instead = {}) => {
  const names = Object.getOwnPropertyNames(object).filter(key => !key.startsWith('_') && !(key in Object.prototype));
  return Object.setPrototypeOf(object, new Proxy(Object.prototype, {
    get: (target, key, receiver) => {
      if (typeof key === 'string' && !key.startsWith('_') && !(key in target) && key !== 'then' && key !== 'toJSON') {
        throw new TypeError(`${name} has no ${key}. ` + (Object.hasOwn(instead, key) ? `Use ${instead[key]}` : `It has: ${names.join(', ')}`));
      }
      return Reflect.get(target, key, receiver);
    },
  }));
};

// The same for a call that wasn't awaited: app.snapshot().includes("Save").
Object.setPrototypeOf(Call.prototype, new Proxy(Object.create(Promise.prototype), {
  get: (target, key, call) => {
    if (typeof key === 'string' && !(key in target) && call.what && key !== 'toJSON') {
      throw new TypeError(`${call.what}() gives a promise, which has no ${key}: write (await ${call.what}(…)).${key}`);
    }
    return Reflect.get(target, key, call);
  },
}));

internal.named(internal.trackAll(internal.Locator.prototype, String), 'A locator');
const expectAnything = internal.expect;
internal.expect = target => {
  const m = expectAnything(target);
  const locator = target instanceof internal.Locator;
  if (locator) {
    internal.trackAll(m, () => `expect(${target})`);
    internal.trackAll(m.not, () => `expect(${target}).not`);
  }
  if (target instanceof Promise) {
    throw new TypeError(`expect() got a promise${target.what ? ` from ${target.what}()` : ''}: await it`);
  }
  internal.named(m.not, locator ? 'expect(locator)' : 'expect(value)');
  return internal.named(m, locator ? 'expect(locator)' : 'expect(value)');
};
internal.expect.poll = (...args) => {
  const m = internal.expectPoll(...args), name = 'expect.poll(…)';
  internal.named(internal.trackAll(m.not, `${name}.not`), name);
  return internal.named(internal.trackAll(m, name), name);
};
internal.trackedSleep = tracked('sleep', internal.sleep);

const describe = call => call.what + (call.at ? ` at ${call.at}` : '');

// Once the script has ended: { warnings, error }, the calls it didn't await among them. If it ended well those are waited
// for first; error is the first one's failure, which nothing else would tell.
internal.looseCalls = async succeeded => {
  const { run } = internal;
  if (run.calls.size) {
    await internal.sleep(0);   // `await` looks at a call only in the next microtask
  }
  const loose = [...run.calls].filter(c => !c.handled), failures = [];
  for (const c of succeeded ? loose : []) {
    await c.catch(e => failures.push(e));
  }
  const unawaited = loose.map(c => `${describe(c)} was not awaited: the script went on before it had finished`);
  return { warnings: [...run.warnings, ...unawaited], error: failures[0] };
};

// `fn` once the promises that are settled by now have gone on.
internal.queue = async fn => {
  await null;
  fn();
};

// What a script is in the middle of, outermost call first; '' if nothing.
internal.pendingCall = () => {
  const [call] = [...internal.run.calls].filter(c => !c.done);
  return call ? describe(call) : '';
};
