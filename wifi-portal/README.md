# wifi-portal

Signs in to Wi-Fi sign-in pages (captive portals) that only want you to accept
their terms: hotels, cafés, airports, visitor networks.

On every network change, `wifi-portal` fetches Apple's probe URL
(`http://captive.apple.com/hotspot-detect.html`). If something other than
Apple answers, a sign-in page is in the way. It then runs **Wi-Fi Portal.app**
(`src/engine.swift`), which loads the page in a hidden WebKit view and
injects `src/accept.js` into every frame. Every 1.2 s the script takes one
step:

1. if an ad is playing (a video, or "You can continue in 10 seconds"), wait
   for it to finish, pressing "Skip ad" if that appears. Ads are muted, and
   ads that wait for a click are started. While an ad plays in a frame, the
   main page waits too;
2. tick the "I agree / accept the terms / acceptable use policy" checkboxes,
   but not newsletter, marketing or "remember me" boxes, and choose "I agree"
   where the page asks with radio buttons;
3. press the best accept/connect button: "Accept & Connect", then "I agree",
   then "Connect / Continue / Get online / Free trial", then
   "Submit / Log in / OK". A "click here" link counts by the sentence around
   it, and links that just reload the page are skipped;
4. if there's nothing to press, scroll terms boxes to the end, since some
   pages only unlock "I agree" once you have.

Frames, framesets, sign-in forms in a frame from another domain, web
components (open shadow roots) and pop-up windows all work: the script runs
in every frame and pop-up and searches shadow roots, and a pop-up gets its own
hidden window, so a page that plays its ad in one (Boingo) can wait for it.
Card-style options (a title, then a description) are judged by their title,
and never pressed if they show a price. Account buttons ("Log in with an
existing account", "Sign up", members) are left alone.

It never presses decline, pay, buy, premium or social-login buttons. It
never types into fields, and it skips a button whose form has empty required
fields. The engine checks the probe URL every 1.5 s and stops once it gets
through. It stops early if the page only goes further with typing (after
about 6 s), and gives up after 75 s, or up to 4 min while ads play. If it
pressed something and the page went quiet without letting it through, it
reloads the sign-in page and tries again, at most twice. Anything it has
pressed three times without getting through is skipped from then on.

The app posts a notification when it signs you in, when the page wants
something typed (room number, email, voucher, password), or when it gives up.
Click the notification to open the sign-in page in your default browser.
Notifications show as "Wi-Fi Portal" in System Settings › Notifications.
After a failure it leaves that network alone until the network changes.

## Rules

Rules run in this order, and each one applies only when its `match` regex
matches the page URL:

1. your recipes in `~/.config/wifi-portal/recipes.json` (see
   `recipes.example.json`): `tick` selectors to check, then the first visible
   `click` selector to press;
2. built-in vendor rules (Cisco Meraki, Cisco ISE, Aruba ClearPass) at the top
   of `src/accept.js`;
3. generic text matching.

To write a recipe for a portal the generic rules get wrong, run
`wifi-portal --show` on that network, watch what it does, and copy the
page's selectors from Safari's Web Inspector.

## Install

```sh
brew install amichaelyu/tap/wifi-portal
wifi-portal install-agent      # uninstall-agent to remove it
```

The agent runs `wifi-portal` on every network change (configd rewrites
`/var/run/resolv.conf`) and every 10 minutes.

`install-agent` also asks macOS to allow notifications from Wi-Fi Portal.

From a checkout, `wifi-portal/bin/wifi-portal install-agent` works too. It
builds `.build/Wi-Fi Portal.app` with `build.sh` (needs the Xcode command line
tools) and rebuilds it whenever `src/` changes. Recipes take effect on the
next run.

## Test

`test/run.sh` runs the real agent against fake sign-in pages
(`test/pages/`, several copied from real portal products; see its README)
served by `test/portal_server.py`, and prints what each one
ticked, pressed and sent as a notification, and what reached the fake portal.
It points the agent there with `WIFI_PORTAL_PROBE`, and needs `uv` and
`ffmpeg` (for the ad video).

## Use

```sh
wifi-portal            # check now
wifi-portal --force    # retry a network it already failed on
wifi-portal --show     # retry with the sign-in page visible
wifi-portal open       # open the sign-in page in your browser
tail -f ~/Library/Logs/wifi-portal.log
```

Apple's own sign-in window still pops up and closes once the agent gets
through. To stop it popping up at all:

```sh
sudo defaults write /Library/Preferences/SystemConfiguration/com.apple.captive.control Active -bool false
```

Many portals remember you by the Mac's Wi-Fi hardware address. If one keeps
asking again, set Private Wi-Fi Address to Fixed for that network in System
Settings › Wi-Fi › Details.
