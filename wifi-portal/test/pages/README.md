# Test sign-in pages

`test/run.sh` serves each `<name>.html` here as a fake captive portal (see
`../portal_server.py`). Frames, follow-up pages and assets are in `parts/`.
Pressing the wrong thing lands on `/decline`, `/pay`, `/too-early` or a
`REJECTED` sign-in, which the run reports.

## From real products

Copied from the product's own template, with its template variables filled in
and the sign-in URL pointed at the fake portal. Each file says where it came
from in its first comment.

| Page | Source | License |
|---|---|---|
| `nodogsplash.html` | nodogsplash `resources/splash.html` (OpenWrt hotspots) | GPL-2.0 |
| `opennds.html` + `parts/opennds-*.html` | openNDS `theme_click-to-continue-basic.sh` (accept → thank-you → landing) | GPL-2.0 |
| `opnsense.html` + `parts/js/jquery-3.5.1.min.js` | OPNsense `captiveportal/htdocs_default/index.html` (jQuery app, signs in through its API) | BSD-2-Clause (jQuery: MIT) |
| `pfsense-terms.html`, `pfsense-voucher.html` | pfSense `get_default_captive_portal_html()` (terms box enables Login; voucher variant) | Apache-2.0 |
| `mikrotik-trial-link.html` | MikroTik hotspot `login.html` from grafjo/mikrotik-hotspot-webinterface ("Free trial available, click here") | MIT |

## Modelled on real portals

Written for these tests, following a pattern seen on real portals:
`meraki.html` (Meraki click-through splash), `mikrotik-trial-button.html`
(MikroTik "Free Trial" button), `radio-consent.html` (Cisco controller web
consent), `redirect-chain.html` (CoovaChilli-style redirect pages),
`boingo-ord.html` and `boingo-phx.html` (Boingo airport Wi-Fi as Boingo and
the airports describe it: "Watch Ad to Connect"; "Get Online Now", then
"Complimentary Wi-Fi offer courtesy of our sponsors" with the ad in a pop-up),
`frameset.html`, `cross-origin.html` (sign-in form in a frame from another
domain), `shadow-dom.html` (web component), `scroll-terms.html` (scroll to the
end to agree), the ad pages (`hotel-video-ad`, `click-to-play-ad`,
`countdown`, `iframe-ad`, `skip-ad`) and the rest.
