# singularity-nearby

> [!IMPORTANT]
> Report bugs and request features in the
> [Singularity Desktop tracker](https://github.com/singularityos-lab/singularity-desktop/issues/new/choose).

Nearby service for the [Singularity Desktop Environment](https://github.com/singularityos-lab): connects phones and other nearby devices.

## Requirements

- [Meson](https://mesonbuild.com/) >= 0.59
- The Foundation compiler (`foundationc`)
- [libsinty](https://github.com/singularityos-lab/libsinty) and [sit](https://github.com/singularityos-lab/sit), next to this repository in `libsinty-own`
- gnutls

## Build & Install

```sh
meson setup build
meson compile -C build
meson install -C build
```

`-Dfoundation_binary=PATH` installs a program that was built before.
`-Dlegacy_vala=true` builds the former Vala implementation in `legacy/`.

## Relay

Devices and people outside the local network connect through a relay. The
default is `wss://relay.sinty.dev`; packagers change it with
`-Ddefault_relay=`, or with a `"relay"` entry in the JSON file named by
`-Dbuild_secrets=` (the same file that carries the built-in OAuth clients).
Administrators override it with `Relay=` in `nearby.conf`, and every user can
pick another relay or turn it off in Settings.

The relay in [`relay/`](relay) is a Cloudflare Worker. It pairs two
connections per room and forwards their bytes; it cannot read them, because
both ends run TLS through it and prove they hold the invitation code.

```sh
cd relay
npx wrangler deploy
node test.mjs https://relay.example.org
```

`tests/collab_internet.py` runs two services against a relay; set
`NEARBY_TEST_RELAY` (for example to `ws://127.0.0.1:8787` from
`npx wrangler dev`) to include it in `meson test`.

## License

GPL-3.0-only - see [LICENSE](LICENSE).

## Use of Generative AI

Maintainers may use generative AI tools as assistants while working on singularity-nearby. Non-trivial assisted commits disclose the tool, model, and scope of the work.

AI tools may assist with code comments, documentation, repetitive code, and issue triage. Maintainers make project decisions and review every assisted change before it is merged.

Use these trailers for non-trivial assisted commits:

```plain
Assisted-by: <tool>:<model-version>
AI-Scope: <what the tool generated and the prompt or a short prompt summary>
```

Single-line completions, renames, and formatting changes do not need trailers.

Coding agents must also follow [AGENTS.md](AGENTS.md) before changing files,
creating commits, or opening pull requests.
