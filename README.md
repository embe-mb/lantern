# Lantern

An Android app for a Zigbee home. It talks straight to
[Zigbee2MQTT](https://www.zigbee2mqtt.io): no Home Assistant, Matter, Hue
bridge, bridge emulator, cloud or account.

- **Rooms** (Zigbee2MQTT groups) with one-tap scenes.
- **Scenes** made by setting each light as it should look, animations
  included, with the changes shown live on the lights.
- **Hue animations** (candle, fireplace, underwater, …) with speed and base
  color. Each light offers what it says it supports.
- **Updates that say what they change**, and what the version you have now
  does, for every device. Notes come from Philips', IKEA's and Third Reality's
  own pages; for other brands from Zigbee2MQTT's firmware lists. When a maker
  has published nothing, the app says that. It also says when a maker lists a
  version that cannot be installed over Zigbee, as with IKEA's Matter bulbs.
- **Updates Zigbee2MQTT itself**, for installations made with git. The app shows
  what a new release changes for the devices you own.
- Pairing, naming, removing and settings for any device Zigbee2MQTT knows.

## What it needs

A phone has no Zigbee radio, so something at home must run the network: a
Zigbee stick and Zigbee2MQTT 2.x with its web page (`frontend`) enabled. The
app finds it on the home network, or takes the address you would open in a
browser. Android 8 or newer.

Set `frontend.auth_token` in Zigbee2MQTT if others use your network: without
it, anyone who can open the page can control the lights. Do not expose the
page to the internet.

## How scenes work

Zigbee keeps scenes inside the bulbs, but only on/off, brightness and color.
The app writes such a scene to each light (so remotes and Home Assistant can
use it) and keeps the rest, animations included, as a small text in the
group's options in Zigbee2MQTT's `configuration.yaml` (`lantern_scenes`).
Some lights have room for only a few scenes. When one refuses, the app
remembers that and sets that light itself whenever the scene is used.

Others accept a scene but bring back only its brightness, not its color (Third
Reality and IKEA bulbs do). The app sets those itself too. It also asks every light for
its color after a scene, so it finds other models that do this.

Started from a remote, a scene therefore shows its colors but not its
animations; those are started by the app.

A color, a brightness and an animation are sent as separate messages. Sent
together, Zigbee2MQTT starts the animation and then stops it with the color.

## How rooms work

A room command goes out once, to all lights together, and none confirms it.
The app asks each light afterwards and repeats the command for any that missed
it.

New rooms get a number that was not used before. Lights keep the scenes of
deleted rooms, and those would otherwise turn up in a new room.

## How Zigbee2MQTT is updated

It has no command for this, so the app gives it a small extension
(`assets/lantern_update.cjs`) that:

1. downloads, builds and test-loads the release in a separate folder, while
   everything keeps working;
2. backs up the settings and device list to `data/lantern_update`, stops
   Zigbee2MQTT and switches the files;
3. puts the old version back if the new one does not start, also after a power
   cut halfway.

The app removes the extension once you have seen the result. It refuses while a
device is being updated, for changed or development versions, and for a new main
version (3.0), which needs its instructions read. Something must start Zigbee2MQTT again when it stops,
such as a service or a script that loops. Docker, the Home Assistant add-on and
systemd services of type `notify` cannot be updated this way; the app says what
to do instead. Tested on Windows; the steps are the same on Linux, but not tried.

## Internet use

The list of Zigbee2MQTT releases on GitHub, at most twice a day, and release
notes when you look at a device's firmware. For those the app
reads philips-hue.com, ikea.com or thirdreality.com if you have a device of that
make, the public Matter ledger (on.dcl.csa-iot.org) for IKEA's Matter bulbs, and
Zigbee2MQTT's firmware lists on GitHub for other brands.

## Building

    bash tool/build_apk.sh          # out/lantern-android-<abi>.apk
    flutter test
    dart run tool/mock_hub.dart     # a pretend home on port 8080

`keystore/` holds the signing key, made by the first build. Back it up:
Android refuses an update signed with a different one.
