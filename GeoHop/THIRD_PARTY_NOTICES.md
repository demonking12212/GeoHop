# Third-party software

## idevice

- Source: https://github.com/jkcoxson/idevice (commit pinned in `.github/workflows/build.yml`)
- Author: Jackson Coxson and contributors
- Licence: MIT

GeoHop's build downloads and compiles idevice's C interface (`idevice-ffi`) and links it
into the app unchanged. The full licence text from that project is copied to
`vendor/idevice/LICENSE-idevice.txt` during each build.

idevice also pulls in its own open-source Rust dependencies (for example tokio, rustls, plist),
each under its own permissive licence. See idevice's `Cargo.lock` for the complete list.
