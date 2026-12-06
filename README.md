![Troupe](Branding/AppStoreAssets/Midnight/Exports/header-3840x1646.png)

# Troupe

Troupe is a native iPhone, iPad and Mac app for chatting with the bots on your own
[Hermes](https://github.com/NousResearch/hermes-agent) server.

[Download Troupe for iPhone and iPad on the App Store](https://apps.apple.com/app/troupe-for-hermes/id6833103748).
To use it on a Mac, build it from source.

- Keep one ongoing conversation with each bot.
- Send photos and files.
- Answer questions and approve actions.
- Choose the model for each conversation.
- See each bot's routines and recent runs.

Troupe connects directly to your server. It has no analytics or tracking, and there's
no Troupe server in between.

## Connect to your server

You need a Hermes server with Webapp enabled, password sign-in, and an address your
device can reach. HTTPS is recommended, because HTTP doesn't encrypt your password or
chats. Troupe is tested with Hermes v0.23.3. The [server setup guide](docs/server-setup.md)
has the steps.

You can also open the sample preview in the app without a server.

## Build from source

You need a Mac with Xcode 26 or later, Python 3, Ruby, and
[XcodeGen](https://github.com/yonaskolb/XcodeGen). The app runs on iOS 17 and macOS 14
or later.

To run the Mac app with sample data:

```sh
BOTS_MAC_SIGN_IDENTITY=- bash scripts/run-macos.sh --demo
```

To run it on an iPhone or iPad, create the Xcode project and open it:

```sh
bash scripts/release.sh project --output .build/development-project
open .build/development-project/PersonalBots.xcodeproj
```

Select the **PersonalBots-iOS** scheme and a simulator, then run. To use your own
device, choose your signing team and change the bundle identifier to your own.

The [building guide](docs/building.md) covers signing and other build options.

## Run the tests

```sh
bash scripts/release.sh check
```

The tests run offline and never contact a Hermes server. See [testing](docs/testing.md)
for the interface tests and screenshots.

## License

The code is available under the [MIT License](LICENSE). The Troupe name, icon and
artwork, including everything in `Branding/` and the image files in `Resources/`, are
not covered by it. If you publish your own version, use a different name and icon.

Troupe includes work from other projects, listed in
[third-party notices](THIRD_PARTY_NOTICES.md).

Troupe is an independent app. It isn't affiliated with or endorsed by Nous Research.
