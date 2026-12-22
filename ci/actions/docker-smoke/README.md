# docker-smoke

Parameterized smoke test for the React/nginx production images (the `scripts/docker-smoke.sh`
each React repo used to copy). There is no shared nginx base image: CSP and templates differ
per app, so the action tests behaviour, not a layout.

Runs the image non-root (101:101), read-only with a `/tmp` tmpfs, all capabilities dropped,
then checks `/healthz`, the SPA shell and deep-link fallback, `index.html` revalidation,
`nosniff`, immutable hashed assets, a 404 for a missing asset, a mounted `/config.json`
(`no-store`) and no server version. With `federation-expose` it also checks the remote entry
(CORS, JavaScript, revalidation) and that `mf-manifest.json` exposes the module.

| Input | Default | |
|---|---|---|
| `image` | required | image to test (built with `load: true`) |
| `port` | required | the app's `PORT` |
| `config-json` | `{"apiBaseUrl":"http://api.example.test"}` | body mounted as `/config.json` and expected back |
| `federation-expose` | empty | e.g. `./RunbookApp`; enables the Module Federation checks |
| `user` | `101:101` | uid:gid |
| `web-root` | `/usr/share/nginx/html` | where the image serves files |

```yaml
- uses: docker/build-push-action@v6
  with: { context: ., load: true, tags: react-flags:smoke }
- uses: agrippa-io/github-actions/ci/actions/docker-smoke@v1
  with:
    image: react-flags:smoke
    port: 4510
```

Module Federation remote:

```yaml
- uses: agrippa-io/github-actions/ci/actions/docker-smoke@v1
  with:
    image: react-runbooks:smoke
    port: 4506
    config-json: '{"runbooksApiBaseUrl":"http://runbooks.example.test"}'
    federation-expose: ./RunbookApp
```

Locally (`ci:local`), run the script directly: `SMOKE_FEDERATION=./RunbookApp ci/actions/docker-smoke/smoke.sh <image> <port>`
(see the env vars in its header).
