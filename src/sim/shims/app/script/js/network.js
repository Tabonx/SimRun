// network.js — app.route, app.unroute and app.network: the app's HTTP requests, after Playwright's page.route. And the
// URLs it opens in other apps.

const errors = {
  failed: -1, timedout: -1001, namenotresolved: -1003, connectionrefused: -1004, connectionfailed: -1004, connectionreset: -1005,
  internetdisconnected: -1009, badresponse: -1011, certificate: -1202, aborted: -999,
};

// A URL pattern as Playwright has them: a glob (`*` within a path part, `**` across, `?` one character, {a,b}), a RegExp,
// or a function of the URL.
const matcher = pattern => {
  if (pattern instanceof RegExp) {
    return url => pattern.test(url);
  }
  if (typeof pattern === 'function') {
    return url => !!pattern(new String(url).toString());
  }
  let re = '', depth = 0;
  for (let i = 0; i < pattern.length; i++) {
    const c = pattern[i];
    if (c === '*') {
      const all = pattern[i + 1] === '*';
      i += all;
      re += all ? '.*' : '[^/]*';
    } else if (c === '{') {
      depth++;
      re += '(?:';
    } else if (c === '}' && depth) {
      depth--;
      re += ')';
    } else if (c === ',' && depth) {
      re += '|';
    } else {
      re += c.replace(/[.+^${}()|[\]\\?]/g, '\\$&');
    }
  }
  const whole = new RegExp(`^${re}$`);
  return url => whole.test(url);
};

const statusTypes = { json: 'application/json', html: 'text/html; charset=utf-8', text: 'text/plain; charset=utf-8' };
const fulfilled = ({ status = 200, headers = {}, contentType, body, json, base64 }) => {
  const all = { ...headers };
  if (json !== undefined) {
    body = JSON.stringify(json);
    contentType = contentType ?? statusTypes.json;
  }
  if (contentType || !Object.keys(all).some(h => h.toLowerCase() === 'content-type')) {
    all['Content-Type'] = contentType ?? statusTypes.text;
  }
  return base64 !== undefined ? { status, headers: all, body: base64, base64: true } : { status, headers: all, body: body ?? '' };
};

const routes = [];   // the newest first, each with the run of its script and what runs a function as that script
const asked = new Set();   // what those are still to answer: { run, route }
const ask = (request, decide) => {
  const next = from => {
    let at;
    try {
      at = routes.findIndex((r, i) => i >= from && r.matches(request.url));
    } catch (e) {
      native.network.log(`route ${request.method} ${request.url}: ${e}`);
      decide({ error: errors.failed });
      return;
    }
    if (at < 0) {
      decide(null);
      return;
    }
    const { handler, run, inScript } = routes[at];
    if (typeof handler !== 'function') {
      decide(fulfilled(handler));
      return;
    }
    let decided = false;
    const once = f => (...args) => {
      if (decided) {
        throw new Error('This request has been answered already');
      }
      decided = true;
      asked.delete(waiting);
      f(...args);
    };
    const route = {
      request: () => request,
      fulfill: once(response => decide(fulfilled(response ?? {}))),
      abort: once((why = 'failed') => decide({ error: typeof why === 'number' ? why : errors[why] ?? errors.failed })),
      continue: once(() => decide(null)),
      fallback: once(() => next(at + 1)),
    };
    const waiting = { run, route };
    asked.add(waiting);
    const failed = e => {
      native.network.log(`route ${request.method} ${request.url}: ${e}`);
      if (!decided) {
        route.abort();
      }
    };
    inScript(() => {
      try {
        Promise.resolve(handler(route, request)).catch(failed);
      } catch (e) {
        failed(e);
      }
    });
  };
  next(0);
};

const check = () => {
  if (!native.network.available) {
    throw new Error('This app was launched with NETWORK_DISABLE');
  }
};

internal.network = {
  // A cancelled script's functions never run again: its requests go on, and its routes are gone.
  cancelled: run => {
    routes.splice(0, routes.length, ...routes.filter(r => r.run !== run));
    [...asked].filter(a => a.run === run).forEach(a => a.route.continue());
    if (!routes.length) {
      native.network.router?.(null);
    }
  },
  // handler: a function of (route, request), or the response itself
  route: (pattern, handler) => {
    check();
    if (!handler) {
      throw new TypeError('route needs a function of (route, request), or the response: app.route("**/items", { json: [] })');
    }
    routes.unshift({ pattern, matches: matcher(pattern), handler, run: internal.run, inScript: native.network.scope() });
    native.network.router(ask);
  },
  unroute: pattern => {
    const keep = pattern === undefined ? [] : routes.filter(r => String(r.pattern) !== String(pattern));
    routes.splice(0, routes.length, ...keep);
    if (!routes.length) {
      native.network.router(null);
    }
  },
  api: {
    requests: (pattern = '**') => {
      check();
      const matches = matcher(pattern);
      return native.network.requests().filter(r => matches(r.url));
    },
    setOffline: offline => {
      check();
      native.network.conditions(offline ? { offline: true } : null);
    },
    // { latency: ms, bytesPerSecond }; nothing: as fast as it is
    setConditions: conditions => {
      check();
      native.network.conditions(conditions ?? null);
    },
  },
};

let given = 0;   // how many of the opened URLs waitForOpenedURL has been through
internal.openedURLs = (pattern = '**') => {
  const matches = matcher(pattern);
  return native.openedURLs().filter(o => matches(o.url));
};
// The next one that no earlier call has given, so also one opened just before the call.
internal.waitForOpenedURL = async (pattern = '**', { timeout = internal.defaults.timeout } = {}) => {
  const matches = matcher(pattern);
  const { done, opened } = await internal.poll(() => {
    const all = native.openedURLs(), at = all.findIndex((o, i) => i >= given && matches(o.url));
    given = at < 0 ? given : at + 1;
    return { done: at >= 0, opened: all[at] };
  }, timeout);
  if (!done) {
    const others = native.openedURLs().map(o => o.url);
    throw new Error(`waitForOpenedURL: the app opened no URL like ${pattern} within ${timeout} ms` +
                    (others.length ? `. Opened so far, each given once: ${others.join(', ')}` : ''));
  }
  return opened;
};
