function localSource(src) {
  const url = new URL(src, location.href);
  return /^https?:$/.test(url.protocol) && url.origin === location.origin ? url.href : null;
}

const key = src => localSource(src) || src;

export async function fetchPhoto(src, signal, priority) {
  if (!src || signal.aborted) return null;
  const url = localSource(src);
  if (!url) return src;
  try {
    const response = await fetch(url, {signal, priority});
    if (!response.ok) return null;
    const blob = await response.blob();
    return signal.aborted ? null : URL.createObjectURL(blob);
  } catch {
    return null;
  }
}

export function releasePhoto(src) {
  if (src?.startsWith("blob:")) URL.revokeObjectURL(src);
}

// Each rendered screen shares previews, including URLs that cannot be cached by the browser.
export function photoLoading(signal) {
  const entries = new Map();
  const waiting = new Set();
  const thumbnails = new WeakMap();
  let visible = 0;
  let background = 0;
  let scheduled = false;
  let started = false;
  let observed = 0;
  let initialVisibilityKnown = false;

  function load(src, priority = "high") {
    if (!src || signal.aborted) return Promise.resolve(null);
    src = key(src);
    waiting.delete(src);
    if (entries.has(src)) return entries.get(src).promise;
    const entry = {};
    entries.set(src, entry);
    if (priority === "low") background++;
    else visible++;
    entry.promise = fetchPhoto(src, signal, priority).then(result => {
      if (signal.aborted) {
        releasePhoto(result);
        return null;
      }
      if (result) entry.result = result;
      else entries.delete(src);
      return result;
    }).finally(() => {
      if (priority === "low") background--;
      else visible--;
      schedule();
    });
    return entry.promise;
  }

  function schedule() {
    if (!started || (observed && !initialVisibilityKnown) || scheduled || signal.aborted ||
        visible || background >= 2 || !waiting.size) return;
    scheduled = true;
    const run = () => {
      scheduled = false;
      while (!signal.aborted && !visible && background < 2 && waiting.size) {
        load(waiting.values().next().value, "low");
      }
    };
    if (window.requestIdleCallback) window.requestIdleCallback(run, {timeout: 500});
    else setTimeout(run, 0);
  }

  function queue(photos) {
    if (signal.aborted) return;
    for (const {data} of photos) {
      if (data && !entries.has(key(data))) waiting.add(key(data));
    }
    schedule();
  }

  function show(img, src) {
    return load(src).then(result => {
      if (!result || signal.aborted) return;
      img.hidden = false;
      img.src = result;
    });
  }

  const observer = new IntersectionObserver(records => {
    initialVisibilityKnown = true;
    for (const {isIntersecting, target} of records) {
      if (!isIntersecting) continue;
      observer.unobserve(target);
      show(target, thumbnails.get(target));
    }
    schedule();
  });
  signal.addEventListener("abort", () => {
    observer.disconnect();
    waiting.clear();
    for (const {result} of entries.values()) releasePhoto(result);
    entries.clear();
  }, {once: true});

  return {
    load, queue, show,
    start() { started = true; schedule(); },
    cached: src => src && entries.get(key(src))?.result,
    thumbnail(img, photo) {
      const source = photo.thumb || photo.data;
      if (!source || signal.aborted) return img;
      const src = key(source);
      observed++;
      thumbnails.set(img, src);
      if (!entries.has(src)) waiting.add(src);
      observer.observe(img);
      return img;
    }
  };
}
