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
    return url => new RegExp(pattern).test(url);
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

const defined = values => Object.fromEntries(Object.entries(values).filter(([, v]) => v !== undefined).map(([k, v]) => [k, String(v)]));
const isType = name => name.toLowerCase() === 'content-type';

// What route.fetch() gives, after Playwright's APIResponse, and what each was made from.
const answers = new WeakMap();
const fetched = answer => {
  const { status, url, headers, text } = answer;
  const response = internal.named(internal.trackAll({
    status: () => status,
    ok: () => status >= 200 && status < 300,
    url: () => url,
    headers: () => Object.fromEntries(Object.entries(headers).map(([k, v]) => [k.toLowerCase(), v])),
    text: async () => text,
    json: async () => JSON.parse(text),
  }, 'response'), 'A response');
  answers.set(response, answer);
  return response;
};

const statusTypes = { json: 'application/json', html: 'text/html; charset=utf-8', text: 'text/plain; charset=utf-8' };
const fulfilled = ({ response, status, headers, contentType, body, json, base64 }) => {
  const real = answers.get(response);
  if (response && !real) {
    throw new TypeError('fulfill: response is what `await route.fetch()` gives');
  }
  status = status ?? real?.status ?? 200;
  const all = { ...headers ?? real?.headers };
  if (real) {   // they are about what was sent, not about the text it was unpacked to
    Object.keys(all).filter(h => /^(content-encoding|content-length|transfer-encoding)$/i.test(h)).forEach(h => delete all[h]);
  }
  if (json !== undefined) {
    body = JSON.stringify(json);
    contentType = contentType ?? statusTypes.json;
  }
  if (contentType || !Object.keys(all).some(isType)) {
    Object.keys(all).filter(isType).forEach(h => delete all[h]);
    all['Content-Type'] = contentType ?? statusTypes.text;
  }
  base64 = base64 ?? (body === undefined ? real?.base64 : undefined);
  return base64 !== undefined ? { status, headers: all, body: base64, base64: true } : { status, headers: all, body: body ?? '' };
};

const routes = [];   // the newest first, each with the run of its script and what runs a function as that script
const asked = new Set();   // what those are still to answer: { run, route }
const ask = (request, decide, fetch) => {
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
    const answer = once(decide);
    const route = internal.named(internal.trackAll({
      request: () => request,
      fetch: ({ url, method, headers, postData, ...rest } = {}) => new Promise((resolve, reject) => {
        if (Object.keys(rest).length) {
          throw new TypeError(`route.fetch takes { url, method, headers, postData }, not ${Object.keys(rest).join(', ')}`);
        }
        if (postData !== undefined && typeof postData !== 'string') {
          headers = headers ?? request.headers;
          headers = Object.keys(headers).some(isType) ? headers : { ...headers, 'Content-Type': statusTypes.json };
          postData = JSON.stringify(postData);
        }
        const changes = { ...defined({ url, method, postData }), ...headers && { headers: defined(headers) } };
        fetch(changes, a => a.error ? reject(Object.assign(new Error(a.error), { code: a.code })) : resolve(fetched(a)));
      }),
      fulfill: response => answer(fulfilled(response ?? {})),
      abort: once((why = 'failed') => decide({ error: typeof why === 'number' ? why : errors[why] ?? errors.failed })),
      continue: once(() => decide(null)),
      fallback: once(() => next(at + 1)),
    }, 'route'), 'route');
    const waiting = { run, route };
    asked.add(waiting);
    const failed = e => {
      native.network.log(`route ${request.method} ${request.url}: ${e}`);
      if (!decided) {
        route.abort(e?.code);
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
      const matches = matcher(pattern), peers = native.network.peers(), { warnings } = internal.run;
      const unseen = "requests() lists what the app loads with URLSession. Its own sockets, which it can't see, were opened to ";
      if (peers.length) {
        internal.run.warnings = [...warnings.filter(w => !w.startsWith(unseen)), unseen + peers.join(', ')];
      }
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
