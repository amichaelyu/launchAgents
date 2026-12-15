# wifi-portal

Signs in to Wi-Fi sign-in pages (captive portals) that only want you to accept
their terms: hotels, cafés, airports, visitor networks.

On every network change, `wifi-portal` fetches Apple's probe URL
(`http://captive.apple.com/hotspot-detect.html`). If something other than
Apple answers, a sign-in page is in the way. It then runs `wifi-portal-engine`,
which loads the page in a hidden WebKit view and injects `src/accept.js` into
every frame. Every 2.5 s the script takes one step:

1. tick the "I agree / accept the terms / acceptable use policy" checkboxes,
   but not newsletter, marketing or "remember me" boxes;
2. press the best accept/connect button: "Accept & Connect", then "I agree",
   then "Connect / Continue / Get online", then "Submit / Log in / OK".

It never presses decline, pay, buy, premium or social-login buttons. It
never types into fields, and it skips a button whose form has empty required
fields. The engine checks the probe URL every 3 s and stops once it gets
through, or after 75 s.

You get a notification when it signs you in, when the page wants something
typed (room number, email, voucher, password), or when it gives up. After a
failure it leaves that network alone until the network changes.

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

From a checkout, `wifi-portal/bin/wifi-portal install-agent` works too. Its
first run builds `.build/wifi-portal-engine` with `swiftc`, which needs the
Xcode command line tools, and rebuilds it whenever `src/engine.swift` changes.
Changes to `accept.js` and recipes take effect on the next run.

## Use

```sh
wifi-portal            # check now
wifi-portal --force    # retry a network it already failed on
wifi-portal --show     # retry with the sign-in page visible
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
