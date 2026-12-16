Compiled stylesheets of the official T3 Code web client, copied from the shipped client bundles. MIT licensed, see LICENSE.

- `main.css`: v0.1.17-nightly.20261216.6316, `client/assets/ownerWindow-DAFNICwm.css`. Input for the component reference tools and the stylesheet the current tokens come from. From 6316 the bundle has no `main-*.css`: Vite names the app stylesheet after the shared chunk it lands in, and `index-*.js` loads it. Find it by the `.css` path the entry chunk names.
- `main-5258.css`: v0.1.13-nightly.20261125.5258, `client/assets/main-DY6PYWI3.css`. Previous stylesheet, retained to audit the 6316 token changes.
- `main-4928.css`: v0.1.11-nightly.20261119.4928, `client/assets/main-Cdq43S6I.css`. Retained to audit the 5258 token changes.
- `main-3824.css`: v0.1.4-nightly.20261028.3824, `client/assets/main-Bph4ghsZ.css`. Previous stylesheet, retained to audit the 4928 token changes.
- `main-3814.css`: v0.1.4-nightly.20261028.3814, `client/assets/main-Bp5xFxkG.css`.
- `main-3669.css`: v0.1.3-nightly.20261025.3669, `client/assets/main-Bi2TGrCG.css`. Previous stylesheet, retained to audit the token changes and preserve CandyWrapper's own themes.
