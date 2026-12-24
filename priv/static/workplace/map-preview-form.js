// The editor renders the image once. A visit to the booking page only reads the image.
export function prepareMapPreview(form, readPoint, output, status, pending, savedPreview) {
  const keyOf = point => point && JSON.stringify(point);
  let capture;
  let latestSubmission = 0;
  let resubmitting = false;
  let editCount = 0;
  const edited = () => { editCount++; };

  function prepare() {
    const point = readPoint();
    const key = keyOf(point);
    if (!key || samePoint(point, savedPreview())) return null;
    if (capture?.key !== key) {
      capture = {
        key,
        image: import("./map-preview-image.js")
          .then(({renderMapPreview}) => renderMapPreview(point))
          .catch(() => null)
      };
    }
    return capture;
  }

  async function submit(event) {
    if (resubmitting) return;
    const submission = ++latestSubmission;
    const current = prepare();
    if (!current) {
      status.textContent = "";
      return;
    }

    event.preventDefault();
    event.stopPropagation();

    const submittedAt = editCount;
    status.textContent = pending;
    const image = await current.image;
    // A cached result can resolve before the original submit event has finished.
    await new Promise(resolve => setTimeout(resolve, 0));
    if (latestSubmission !== submission || !form.isConnected || !output.isConnected) return;
    status.textContent = "";
    if (current.key !== keyOf(readPoint()) || editCount !== submittedAt) return;
    if (image) output.value = image;
    else if (capture === current) capture = null;
    resubmitting = true;
    try {
      const submitter = event.submitter?.form === form ? event.submitter : undefined;
      form.requestSubmit(submitter);
    } finally {
      resubmitting = false;
      output.value = "";
    }
  }

  form.addEventListener("submit", submit, true);
  form.addEventListener("input", edited, true);
  form.addEventListener("change", edited, true);
  return {
    prepare,
    destroy() {
      latestSubmission++;
      form.removeEventListener("submit", submit, true);
      form.removeEventListener("input", edited, true);
      form.removeEventListener("change", edited, true);
    }
  };
}

function samePoint({lat, lon, address}, saved) {
  if (!saved) return false;
  const [savedLat, savedLon, savedAddress] = JSON.parse(saved);
  return lat === savedLat && lon === savedLon && address === savedAddress;
}
