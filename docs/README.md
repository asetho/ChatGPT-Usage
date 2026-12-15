# App website

This static site is published from the `gh-pages` branch, `/docs` folder, at
https://asetho.github.io/ChatGPT-Usage/.

Edit this branch to update the website. No package installation or build is required.
Preview with `python3 -m http.server 8765 --directory docs`.

Keep the Google site-verification meta tag in `index.html` so Search Console ownership
remains verified. The sitemap contains the canonical homepage URL. Download links use
GitHub's latest-release page so they remain current without a website release.

The 1.0.39 screenshots show sample usage captured from the released apps in
Mac Dev VM 2 and Win 11 Pro. The Windows captures use 200% display scaling.
The PNGs are in `docs/assets`.
Keep Mac signing and notarization status distinct from the unsigned Windows installer.
