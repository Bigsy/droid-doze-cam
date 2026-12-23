# DroidDozeCam website

This is a static landing page. From the repository root, run
`python3 -m http.server 8168 --bind 127.0.0.1 --directory website` and visit
<http://127.0.0.1:8168/>. Deploy `index.html`, `style.css`, `site.js` and the
`assets/` directory together. Relative asset URLs work under a project subpath.

The [Publish website workflow](../.github/workflows/pages.yml) deploys to
[droiddozecam.bigsy.uk](https://droiddozecam.bigsy.uk/) when a push to `main`
changes `website/` or the workflow itself. To republish the current version,
select **Actions → Publish website → Run workflow** on `main`.

GitHub Pages manages the custom domain and TLS certificate. Keep the
Cloudflare CNAME for `droiddozecam.bigsy.uk` pointed at `bigsy.github.io`
in DNS-only mode. The domain is set in the repository’s Pages settings.

The two DMG links use GitHub’s latest release and depend on the asset name
`DroidDozeCam-macos-arm64.dmg`. The version label reads the public releases
API without credentials. Refresh the fallback version in `index.html` when
updating the page. Downloads still work if the API is unavailable.

The demo simulates a webcam with a still image. It does not use the browser camera or microphone.
Check the phone lock, blur, pause and zoom controls on a desktop and a small
screen after changing the layout.

## Assets

- `app-icon.png` is a smaller copy of the app icon from the parent project.
- `devices.svg` draws the phone, cable and laptop around the sample image.
- `video-call.webp` is a fictional video call generated with OpenAI image generation.
  The background blur mask in `subject.svg` follows this caller in the 16:9 demo.
- `menu.webp` and `settings.webp` show the app with sample data. The preview picture is `video-call.webp`.
  They match `menu.png` and `preview.webp` in `docs/images`.
- The DM Sans variable Latin font is from Fontsource and includes its
  [SIL Open Font License](assets/dm-sans-license.txt).
- The Apple and GitHub marks come from [Simple Icons 13.21.0](https://github.com/simple-icons/simple-icons/tree/13.21.0).
  They identify the download platform and source host.
