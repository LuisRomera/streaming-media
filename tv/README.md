# Streaming Media for televisions

LG with webOS 5 or later and Samsung with Tizen 5.5 or later: those of 2020 and after.

It has two parts:

- **The app** (`src/`), made for the remote control, in TypeScript with SolidJS. The server gives it in
  `http://SERVER:8096/tv/`, so it is always of the same version as the server: updating the server
  updates the televisions.
- **The packages** (`launcher/`, `webos/`, `tizen/`), which put the icon among the applications. They
  only ask for the address of the server, once, and open the app.

## Without installing anything

Open `http://SERVER:8096/tv/` in the browser of the television. It works the same, but some keys of the
remote, like the ones to play and go back, belong to the browser.

## LG

1. In [webostv.developer.lge.com](https://webostv.developer.lge.com) make a free account. In the
   television, install **Developer Mode** from its store, sign in and turn on *Dev Mode Status* and
   *Key Server*. It restarts.
2. In the computer, with the address and the passphrase that Developer Mode shows. The package is also
   [in the releases](https://github.com/LuisRomera/streaming-media/releases/latest), as `Streaming-Media-LG.ipk`:

   ```sh
   cd tv && npm ci && npm run package
   npx ares-setup-device                       # add the television, with the user "prisoner"
   npx ares-novacom --device tv --getkey       # asks for the passphrase
   npx ares-install --device tv dist/media.streaming.tv_1.0.0_all.ipk
   ```

LG removes these applications when Developer Mode expires. Press *Extend* in it from time to time.

## Samsung

Samsung only installs packages signed with a certificate of yours for that television, so this one
can't come ready:

1. Install [Tizen Studio](https://developer.samsung.com/smarttv/develop) with the *TV Extensions* and
   *Samsung Certificate Extension*.
2. In the television, open **Apps**, type `12345` with the remote, turn on *Developer mode*, write the
   address of your computer and restart it.
3. In *Device Manager* connect with the television, and in *Certificate Manager* make a **Samsung**
   certificate, which includes that television. Say it is called `Home`.
4. ```sh
   cd tv && npm ci && npm run package -- --tizen-profile Home
   tizen install -t NAME_OF_THE_TV -n NAME_OF_THE_FILE.wgt -- dist     # the one it has just made
   ```

## Develop

```sh
npm run dev -- --host     # with a server in 127.0.0.1:8096
npm test
npm run build             # into ../frontend/dist/tv: build the frontend before
```

These browsers are Chromium 68 (LG 2020) and 69 (Samsung 2020). `gap` in flex, `aspect-ratio`, `inset`
or `clamp()` don't exist there and fail in silence. `public/compat.js` adds the functions that are missing.
