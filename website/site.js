const demo = document.querySelector('.demo');
const statusLabel = document.querySelector('#status');

// The switches only affect this illustration. No media permissions are needed.
for (const [id, state] of [['sleep', 'locked'], ['blur', 'blurred'], ['pause', 'paused']]) {
  const control = document.getElementById(id);
  control.addEventListener('click', () => {
    const enabled = demo.classList.toggle('is-' + state);
    control.setAttribute('aria-checked', String(enabled));
    if (state === 'paused') statusLabel.textContent = enabled ? 'Paused' : 'Live';
  });
}

const zoom = document.querySelector('#zoom');
function showZoom() {
  const label = zoom.valueAsNumber.toFixed(1) + '×';
  demo.style.setProperty('--zoom', zoom.value);
  const fraction = (zoom.valueAsNumber - zoom.min) / (zoom.max - zoom.min);
  zoom.style.setProperty('--filled', fraction * 100 + '%');
  zoom.setAttribute('aria-valuetext', label);
  document.querySelector('output[for="zoom"]').value = label;
}
zoom.addEventListener('input', showZoom);
showZoom();

// Keep the download independent of the GitHub API and its rate limits.
async function checkVersion() {
  try {
    const response = await fetch('https://api.github.com/repos/Bigsy/droid-doze-cam/releases/latest', {
      referrerPolicy: 'no-referrer',
      credentials: 'omit',
    });
    if (!response.ok) return;
    const release = await response.json();
    if (/^v\d+\.\d+\.\d+$/.test(release.tag_name)) {
      document.querySelector('#version').textContent = release.tag_name;
    }
  } catch {
    // Keep the version from the last site release if GitHub is unavailable.
  }
}
checkVersion();
