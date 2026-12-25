# publish-guides

`agrippa-guide check` and `compile` over a repo's `*.guide.ts`, then drafts the compiled `ui-guide/v1` documents to the UI catalog service (`POST /guides`, ui-guides-1 3.2, D10).

```yaml
- uses: agrippa-io/github-actions/ui/actions/publish-guides@v1
  with:
    api-url: ${{ vars.UI_CATALOG_API_URL }}   # …/ui/v1
    token: ${{ steps.token.outputs.token }}  # ui:publish
```

- **Draft on push:** this action (and the repo's `ci:local`, which runs the same three commands) posts drafts labelled `draft:<sha>`. A draft is never offered to users.
- **Published on merge:** commit the compiler's output folder (`ui-catalog/guides/`: `index.json` and the documents). The catalog service's merge sync publishes it against the catalog version it syncs in the same pass, so a guide goes current in an environment with the build that bundles it. A draft with the same digest is promoted; another document under a published guide `version` is a 409.
- **No credentials:** check and compile still run; the push is skipped with a notice.
- `index.json` is `{ catalogVersion?, kitVersions?, guides: [{ file }] }`. `catalogVersion` names the catalog bundle or panel version the guides were compiled against (or pass `catalog-version`).

Tests: `node --test ui/actions/publish-guides/push.test.mjs`.
