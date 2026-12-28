#!/usr/bin/env bash
# Tests for publish.sh against a local stub API (python3 + jq + curl).
# shellcheck disable=SC2015 # `check && pass || fail`: pass only echoes, never fails
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../publish.sh"
WORK="$(mktemp -d)"
PORT="${PORT:-18737}"
LOG="$WORK/requests.log"
python3 "$HERE/stub_server.py" "$PORT" "$LOG" &
STUB=$!
trap 'kill $STUB 2>/dev/null; rm -rf "$WORK"' EXIT
for _ in $(seq 1 50); do curl -s "http://127.0.0.1:$PORT" > /dev/null 2>&1 && break; sleep 0.1; done

cd "$WORK" || exit 1
echo '{"name":"@agrippa-io/node-demo","version":"1.2.3"}' > package.json
echo '{"openapi":"3.1.0","info":{"title":"Demo API","version":"0.9.0"},"paths":{}}' > openapi.json

fails=0
pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; fails=$((fails + 1)); }
run() { env -i PATH="$PATH" HOME="$HOME" GITHUB_OUTPUT="$WORK/out" DOCS_API_URL="http://127.0.0.1:$PORT/docs/v1/" "$@" "$SCRIPT" > "$WORK/stdout" 2> "$WORK/stderr"; }
# run_args ENV=… -- flags…: the same, with command-line flags after the --.
run_args() {
  local envs=()
  while [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  env -i PATH="$PATH" HOME="$HOME" GITHUB_OUTPUT="$WORK/out" DOCS_API_URL="http://127.0.0.1:$PORT/docs/v1/" "${envs[@]}" "$SCRIPT" "$@" > "$WORK/stdout" 2> "$WORK/stderr"
}
output() { grep "^$1=" "$WORK/out" | tail -1 | cut -d= -f2-; }
last() { tail -1 "$LOG" | jq -r "$1"; }

: > "$WORK/out"
run DOCS_TOKEN=good-token DOCS_SPACE_KEY=platform DOCS_GIT_SHA=0123456789abcdef DOCS_REF_NAME=main \
  && [ "$(output outcome)" = created ] && [ "$(output version)" = 1.2.3 ] && [ "$(output status)" = 201 ] \
  && [ "$(last .path)" = /docs/v1/sources/node-demo/versions/1.2.3 ] \
  && [ "$(last '.body | [.kind, .name, .format, .docSpaceKey, .gitSha] | join(",")')" = "service,Demo API,openapi,platform,0123456789abcdef" ] \
  && pass "main: package name/version defaults, 201 created" || fail "main publish"

run DOCS_TOKEN=good-token DOCS_REF_NAME=main && [ "$(output outcome)" = unchanged ] \
  && pass "same content again: 200 unchanged succeeds" || fail "re-publish"

echo '{"openapi":"3.1.0","info":{"title":"Demo API","version":"0.9.0"},"paths":{"/x":{}}}' > openapi.json
if run DOCS_TOKEN=good-token DOCS_REF_NAME=main; then fail "409 should fail"; else grep -q "bump the version" "$WORK/stderr" && pass "changed content: 409 fails with a hint" || fail "409 message"; fi

run DOCS_TOKEN=good-token DOCS_REF_NAME=develop DOCS_GIT_SHA=abcdef0123456 && [ "$(output version)" = 1.2.3-dev.abcdef0 ] \
  && pass "develop: <version>-dev.<short sha>" || fail "develop version"

run DOCS_TOKEN_URL="http://127.0.0.1:$PORT/token" DOCS_CLIENT_ID=ci DOCS_CLIENT_SECRET=s DOCS_VERSION=2.0.0 DOCS_SOURCE_KEY=other DOCS_KIND=library DOCS_NAME=Other DOCS_SPACE_ID=11111111-1111-1111-1111-111111111111 \
  && [ "$(last .auth)" = "Bearer fetched-token" ] && [ "$(last '.body | [.kind, .name, .docSpaceId] | join(",")')" = "library,Other,11111111-1111-1111-1111-111111111111" ] \
  && [ "$(last '.body.gitSha // "none"')" = none ] \
  && pass "client-credentials token, explicit key/version/kind/name/space id" || fail "client credentials"

if run DOCS_TOKEN=bad DOCS_VERSION=3.0.0; then fail "401 should fail"; else grep -q "answered 401" "$WORK/stderr" && pass "401 fails" || fail "401 message"; fi
if run DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 DOCS_SOURCE_KEY=boom; then fail "500 should fail"; else pass "5xx fails"; fi
if run DOCS_VERSION=4.0.0; then fail "no token should fail"; else grep -q "token, or token-url" "$WORK/stderr" && pass "no token: clear error" || fail "no token message"; fi
if run DOCS_TOKEN=good-token DOCS_SPEC_PATH=missing.json; then fail "missing spec should fail"; else grep -q "spec not found" "$WORK/stderr" && pass "missing spec" || fail "missing spec message"; fi

requests=$(wc -l < "$LOG")
run DOCS_DRY_RUN=true DOCS_REF_NAME=main && [ "$(output outcome)" = dry-run ] && grep -q "PUT http://127.0.0.1:$PORT/docs/v1/sources/node-demo/versions/1.2.3" "$WORK/stdout" \
  && [ "$(wc -l < "$LOG")" = "$requests" ] && pass "dry run sends nothing" || fail "dry run"

# GraphQL (docs-platform-0 5.5): an SDL file, or introspection of a local URL.
cp "$HERE/fixtures/schema.graphql" schema.graphql
run_args DOCS_TOKEN=good-token DOCS_SOURCE_KEY=gql-sdl DOCS_REF_NAME=main -- --graphql schema.graphql \
  && [ "$(output outcome)" = created ] && [ "$(output version)" = 1.2.3 ] \
  && [ "$(last '.body | [.format, .name] | join(",")')" = "graphql,gql-sdl" ] \
  && [ "$(last '.doc.keys | join(",")')" = sdl ] \
  && [ "$(last '.doc.sdlHead')" = '"""A small schema for the publish-docs tests."""' ] \
  && pass "--graphql schema.graphql: format graphql, { sdl }, name defaults to the key" || fail "--graphql sdl"

run_args DOCS_TOKEN=good-token DOCS_SOURCE_KEY=gql-sdl DOCS_REF_NAME=main -- --graphql=schema.graphql && [ "$(output outcome)" = unchanged ] \
  && pass "--graphql=file form, same SDL again: unchanged" || fail "--graphql= form"

run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=gql-env DOCS_VERSION=1.0.0 DOCS_GRAPHQL=schema.graphql DOCS_GRAPHQL_ENDPOINT=/docs/v1/graphql DOCS_NAME="Docs GraphQL" \
  && [ "$(last '.doc.keys | join(",")')" = "endpoint,sdl" ] && [ "$(last .doc.endpoint)" = /docs/v1/graphql ] \
  && [ "$(last .body.name)" = "Docs GraphQL" ] \
  && pass "graphql + graphql-endpoint inputs (env): endpoint rides along" || fail "graphql env inputs"

run_args DOCS_TOKEN=good-token DOCS_SOURCE_KEY=gql-url DOCS_VERSION=1.0.0 -- --graphql-url "http://localhost:$PORT/api/graphql?x=1" \
  && [ "$(last .body.format)" = graphql ] && [ "$(last '.doc.keys | join(",")')" = "__schema,endpoint" ] \
  && [ "$(last .doc.queryType)" = Query ] && [ "$(last .doc.endpoint)" = /api/graphql ] \
  && [ "$(tail -2 "$LOG" | head -1 | jq -r '.graphql.operationName')" = IntrospectionQuery ] \
  && grep -q "introspected http://localhost:$PORT/api/graphql" "$WORK/stdout" \
  && pass "--graphql-url localhost: introspects, sends { __schema, endpoint = URL path }" || fail "--graphql-url"

run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=gql-url2 DOCS_VERSION=1.0.0 DOCS_GRAPHQL_URL="http://127.0.0.1:$PORT/graphql" DOCS_GRAPHQL_ENDPOINT=/v1/graphql \
  && [ "$(last .doc.endpoint)" = /v1/graphql ] && pass "graphql-url (env) with an explicit endpoint" || fail "graphql-url env"

requests=$(wc -l < "$LOG")
run_args DOCS_SOURCE_KEY=gql-dry DOCS_VERSION=1.0.0 -- --graphql-url "http://LOCALHOST:$PORT/graphql" --dry-run \
  && [ "$(output outcome)" = dry-run ] && grep -q '"format": "graphql"' "$WORK/stdout" \
  && [ "$(tail -1 "$LOG" | jq -r .graphql.operationName)" = IntrospectionQuery ] && [ "$(wc -l < "$LOG")" -eq $((requests + 1)) ] \
  && pass "--dry-run with --graphql-url: introspects, publishes nothing" || fail "graphql dry run"

for url in "http://[::1]:1/graphql" "http://docs.localhost:1/graphql" "http://127.0.0.2:1/graphql" "http://host.docker.internal:1/graphql"; do
  run_args DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 -- --graphql-url "$url"
  grep -q "local environment" "$WORK/stderr" && fail "local $url refused" || pass "local graphql-url accepted: $url"
done

for url in "https://api.example.com/graphql" "http://10.0.0.5:4000/graphql" "http://localhost.example.com/graphql" "http://user@evil.com/graphql" "http://evil.com#@localhost/graphql" "http://evil.com?@localhost/" "http://localhost@evil.com/"; do
  if run_args DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 -- --graphql-url "$url"; then fail "non-local $url should fail"; else grep -q "local environment" "$WORK/stderr" && pass "non-local graphql-url refused: $url" || fail "non-local message: $url"; fi
done
if run_args DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 -- --graphql-url "ftp://localhost/graphql"; then fail "ftp should fail"; else grep -q "http(s) URL" "$WORK/stderr" && pass "graphql-url must be http(s)" || fail "scheme message"; fi
if run_args DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 -- --graphql-url "http://localhost:$PORT/graphql-errors"; then fail "errors should fail"; else grep -q "introspection is disabled" "$WORK/stderr" && grep -q "no data.__schema" "$WORK/stderr" && pass "introspection errors: shown, step fails" || fail "introspection errors"; fi
if run_args DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 -- --graphql-url "http://localhost:$PORT/graphql-down"; then fail "503 should fail"; else grep -q "answered 503" "$WORK/stderr" && pass "introspection 503 fails" || fail "introspection 503"; fi
if run_args DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 -- --graphql-url "http://localhost:1/graphql"; then fail "unreachable should fail"; else grep -q "introspection request to" "$WORK/stderr" && pass "unreachable introspection URL fails" || fail "unreachable message"; fi
if run_args DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 -- --graphql schema.graphql --graphql-url "http://localhost:$PORT/graphql"; then fail "both should fail"; else grep -q "not both" "$WORK/stderr" && pass "graphql and graphql-url together refused" || fail "both message"; fi
if run_args DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 -- --graphql missing.graphql; then fail "missing sdl should fail"; else grep -q "GraphQL schema not found" "$WORK/stderr" && pass "missing SDL file" || fail "missing sdl message"; fi
printf '  \n\n' > empty.graphql
if run_args DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 -- --graphql empty.graphql; then fail "empty sdl should fail"; else grep -q "GraphQL schema is empty" "$WORK/stderr" && pass "empty SDL file" || fail "empty sdl message"; fi
if run DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 DOCS_FORMAT=graphql; then fail "graphql with no schema should fail"; else grep -q "needs graphql" "$WORK/stderr" && pass "format graphql without a schema" || fail "no schema message"; fi
if run DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 DOCS_FORMAT=asyncapi DOCS_GRAPHQL=schema.graphql; then fail "asyncapi+graphql should fail"; else grep -q "does not take a GraphQL schema" "$WORK/stderr" && pass "another format with a GraphQL schema refused" || fail "format clash message"; fi
if run_args DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 -- --graphql schema.graphql --graphql-endpoint graphql; then fail "relative endpoint should fail"; else grep -q "must be a path" "$WORK/stderr" && pass "graphql-endpoint must start with /" || fail "endpoint message"; fi
# GraphQL document fields (followups-3 docs-platform-0-85): <graphql>.json by
# convention, an explicit file, or none; merged into the document.
echo '{"info":{"title":"Demo GraphQL"},"components":{"securitySchemes":{"bearerAuth":{"type":"http","scheme":"bearer"}}},"security":[{"bearerAuth":[]},{}]}' > schema.graphql.json
run_args DOCS_TOKEN=good-token DOCS_SOURCE_KEY=gql-doc DOCS_VERSION=1.0.0 -- --graphql schema.graphql --graphql-endpoint /graphql \
  && [ "$(last '.doc.keys | join(",")')" = "components,endpoint,info,sdl,security" ] \
  && [ "$(last '.doc.security | tojson')" = '[{"bearerAuth":[]},{}]' ] && [ "$(last .doc.endpoint)" = /graphql ] \
  && [ "$(last .body.name)" = "Demo GraphQL" ] && grep -q "document fields from schema.graphql.json" "$WORK/stdout" \
  && pass "schema.graphql.json next to the SDL: merged by default, name from info.title" || fail "default graphql document"
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=gql-doc-none DOCS_VERSION=1.0.0 DOCS_GRAPHQL=schema.graphql DOCS_GRAPHQL_DOCUMENT=none \
  && [ "$(last '.doc.keys | join(",")')" = sdl ] && pass "graphql-document none: SDL only" || fail "graphql document none"
echo '{"security":[{}]}' > gql-extra.json
run_args DOCS_TOKEN=good-token DOCS_SOURCE_KEY=gql-doc-flag DOCS_VERSION=1.0.0 -- --graphql schema.graphql --graphql-document gql-extra.json \
  && [ "$(last '.doc.keys | join(",")')" = "sdl,security" ] && [ "$(last '.doc.security | tojson')" = '[{}]' ] \
  && pass "--graphql-document overrides the sibling file" || fail "--graphql-document flag"
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=gql-doc-url DOCS_VERSION=1.0.0 DOCS_GRAPHQL_URL="http://127.0.0.1:$PORT/graphql" DOCS_GRAPHQL_DOCUMENT=gql-extra.json \
  && [ "$(last '.doc.keys | join(",")')" = "__schema,endpoint,security" ] && pass "graphql-document with graphql-url" || fail "graphql document + url"
if run_args DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 -- --graphql-document gql-extra.json; then fail "document without graphql should fail"; else grep -q "needs graphql or graphql-url" "$WORK/stderr" && pass "graphql-document without a GraphQL schema refused" || fail "document without graphql message"; fi
if run_args DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 -- --graphql schema.graphql --graphql-document missing.json; then fail "missing document should fail"; else grep -q "document fields not found" "$WORK/stderr" && pass "missing graphql-document file" || fail "missing document message"; fi
for bad in '[]' 'not json' '{"sdl":"type Query { a: Int }"}' '{"endpoint":"/x"}' '{"__schema":{}}'; do
  echo "$bad" > bad-doc.json
  if run_args DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 -- --graphql schema.graphql --graphql-document bad-doc.json; then fail "bad document $bad should fail"; else grep -q "GraphQL document fields must" "$WORK/stderr" && pass "bad graphql-document refused: $bad" || fail "bad document message: $bad"; fi
done
rm -f schema.graphql.json gql-extra.json bad-doc.json

if run_args DOCS_TOKEN=good-token -- --graphql; then fail "flag with no value should fail"; else grep -q "needs a value" "$WORK/stderr" && pass "--graphql with no value" || fail "no value message"; fi
if run_args DOCS_TOKEN=good-token -- --bogus; then fail "unknown flag should fail"; else grep -q "unknown argument" "$WORK/stderr" && pass "unknown flag" || fail "unknown flag message"; fi

# Event manifest (docs-platform-0 16.3): docs/events.json by convention, an explicit path, or none.
mkdir -p docs
echo '{"produces":[{"topic":"demo.thing.created"}],"consumes":[{"topic":"docs.source.published","group":"demo"}]}' > docs/events.json
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=ev-default DOCS_VERSION=1.0.0 \
  && [ "$(last '.body.events.produces[0].topic')" = demo.thing.created ] && [ "$(last '.body.events.consumes[0].group')" = demo ] \
  && grep -q "with events from docs/events.json" "$WORK/stdout" \
  && pass "docs/events.json is sent as events by default" || fail "default events"

echo '{"produces":[],"consumes":[{"topic":"a.b","group":"g"}]}' > events-alt.json
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=ev-env DOCS_VERSION=1.0.0 DOCS_EVENTS=events-alt.json \
  && [ "$(last '.body.events.consumes[0].topic')" = a.b ] && pass "events input (env) overrides the default" || fail "events env"
run_args DOCS_TOKEN=good-token DOCS_SOURCE_KEY=ev-flag DOCS_VERSION=1.0.0 -- --events events-alt.json \
  && [ "$(last '.body.events.consumes[0].group')" = g ] && pass "--events flag" || fail "--events flag"
run_args DOCS_TOKEN=good-token DOCS_SOURCE_KEY=ev-flag2 DOCS_VERSION=1.0.0 -- --events=events-alt.json \
  && [ "$(last '.body.events.consumes[0].group')" = g ] && pass "--events=file form" || fail "--events= form"
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=ev-none DOCS_VERSION=1.0.0 DOCS_EVENTS=none \
  && [ "$(last '.body | has("events")')" = false ] && pass "events none: no manifest sent" || fail "events none"
run DOCS_DRY_RUN=true DOCS_SOURCE_KEY=ev-dry DOCS_VERSION=1.0.0 && grep -q "events from docs/events.json" "$WORK/stdout" \
  && grep -q '"demo.thing.created"' "$WORK/stdout" && pass "dry run shows the events" || fail "events dry run"
if run DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 DOCS_EVENTS=missing.json; then fail "missing events should fail"; else grep -q "event manifest not found" "$WORK/stderr" && pass "missing event manifest" || fail "missing events message"; fi
for bad in '[]' '{"produces":{}}' '{"consumes":"x"}' '{"produces":[],"emits":[]}' 'not json'; do
  echo "$bad" > bad-events.json
  if run DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 DOCS_EVENTS=bad-events.json; then fail "bad events $bad should fail"; else grep -q "produces / consumes arrays" "$WORK/stderr" && pass "bad event manifest refused: $bad" || fail "bad events message: $bad"; fi
done
rm -r docs
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=ev-absent DOCS_VERSION=1.0.0 && [ "$(last '.body | has("events")')" = false ] \
  && pass "no docs/events.json: no manifest sent" || fail "no events file"

# Recipes (docs-platform-0 8.2, 14.1): docs/recipes/*.md by convention, an explicit directory, or none.
mkdir -p docs/recipes other-recipes/nested
printf -- '---\ntitle: B\n---\n## Step\noperation: listThings\n' > docs/recipes/b-second.md
printf -- '---\ntitle: A\n---\n## Step\n' > docs/recipes/a-first.md
echo 'not a recipe' > docs/recipes/notes.txt
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=rc-default DOCS_VERSION=1.0.0 \
  && [ "$(last '.body.recipes | map(.path) | join(",")')" = "docs/recipes/a-first.md,docs/recipes/b-second.md" ] \
  && [ "$(last '.body.recipes[1].markdown')" = "$(cat docs/recipes/b-second.md)" ] \
  && grep -q "and 2 recipe(s) from docs/recipes" "$WORK/stdout" \
  && pass "docs/recipes/*.md sent as recipes by default, sorted, .md only" || fail "default recipes"
printf -- '---\ntitle: C\n---\n' > other-recipes/c.md
printf -- '---\ntitle: N\n---\n' > other-recipes/nested/n.md
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=rc-env DOCS_VERSION=1.0.0 DOCS_RECIPES=other-recipes/ \
  && [ "$(last '.body.recipes | map(.path) | join(",")')" = "other-recipes/c.md" ] \
  && pass "recipes input (env): another directory, not recursive" || fail "recipes env"
run_args DOCS_TOKEN=good-token DOCS_SOURCE_KEY=rc-flag DOCS_VERSION=1.0.0 -- --recipes other-recipes \
  && [ "$(last '.body.recipes | length')" = 1 ] && pass "--recipes flag" || fail "--recipes flag"
run_args DOCS_TOKEN=good-token DOCS_SOURCE_KEY=rc-flag2 DOCS_VERSION=1.0.0 -- --recipes=other-recipes \
  && [ "$(last '.body.recipes | length')" = 1 ] && pass "--recipes=dir form" || fail "--recipes= form"
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=rc-none DOCS_VERSION=1.0.0 DOCS_RECIPES=none \
  && [ "$(last '.body | has("recipes")')" = false ] && pass "recipes none: none sent" || fail "recipes none"
run DOCS_DRY_RUN=true DOCS_SOURCE_KEY=rc-dry DOCS_VERSION=1.0.0 && grep -q "2 recipe(s) from docs/recipes" "$WORK/stdout" \
  && grep -q '"path": "docs/recipes/a-first.md"' "$WORK/stdout" && grep -q '"markdown": "<' "$WORK/stdout" \
  && pass "dry run lists the recipes, not their text" || fail "recipes dry run"
if run DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 DOCS_RECIPES=missing-dir; then fail "missing recipes dir should fail"; else grep -q "recipes directory not found" "$WORK/stderr" && pass "missing recipes directory" || fail "missing recipes message"; fi
mkdir -p empty-recipes
if run DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 DOCS_RECIPES=empty-recipes; then fail "empty recipes dir should fail"; else grep -q "no \*.md recipes" "$WORK/stderr" && pass "explicit recipes directory with no .md" || fail "empty recipes message"; fi
printf -- '---\ntitle: X\n---\nBROKEN\n' > other-recipes/c.md
if run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=rc-422 DOCS_VERSION=1.0.0 DOCS_RECIPES=other-recipes; then fail "422 should fail"; else grep -q "a recipe does not parse" "$WORK/stderr" && grep -q "unknown operation" "$WORK/stderr" && pass "422: recipe diagnostics shown, step fails" || fail "422 message"; fi
rm -r docs other-recipes empty-recipes
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=rc-absent DOCS_VERSION=1.0.0 && [ "$(last '.body | has("recipes")')" = false ] \
  && pass "no docs/recipes: no recipes sent" || fail "no recipes dir"

# README sections and the dependency manifest (docs-coverage-1 1.5, D4): README.md and
# docs/dependencies.json by convention, explicit paths, or none.
mkdir -p docs
cat > README.md <<'MD'
# Demo

Intro text outside any section.

## Overview

A demo service. Port 4999.

## Use cases

- Create a thing: a caller gets an id.

## Usage

```bash
## not a heading
curl localhost:4999
```

## Changelog

Not a D2 section.

## Architecture ##

```mermaid
graph TD
```

## Dependencies

| Dependency | Kind |
|---|---|
| postgres | datastore |
MD
echo '{"dependencies":[{"name":"postgres","kind":"datastore","purpose":"state","env":"DATABASE_URL"}]}' > docs/dependencies.json
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=rd-default DOCS_VERSION=1.0.0 \
  && [ "$(last '.body.guide.sections | map(.heading) | join(",")')" = "Overview,Use cases,Usage,Architecture,Dependencies" ] \
  && [ "$(last '.body.guide.sections[0].markdown')" = "A demo service. Port 4999." ] \
  && [ "$(last '.body.guide.sections[2].markdown | contains("## not a heading")')" = true ] \
  && [ "$(last '.body.guide.sections | map(.markdown) | any(contains("Not a D2 section") or contains("Intro text"))')" = false ] \
  && [ "$(last '.body.dependencies.dependencies[0].env')" = DATABASE_URL ] \
  && grep -q "and 5 README section(s) and dependencies from docs/dependencies.json" "$WORK/stdout" \
  && pass "README.md D2 sections (fence-aware, fixed headings only) and docs/dependencies.json sent by default" || fail "default guide"

cp README.md alt-README.md; echo '[{"name":"redis"}]' > alt-deps.json
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=rd-env DOCS_VERSION=1.0.0 DOCS_README=alt-README.md DOCS_DEPENDENCIES=alt-deps.json \
  && [ "$(last '.body.dependencies[0].name')" = redis ] && [ "$(last '.body.guide.sections | length')" = 5 ] \
  && pass "readme and dependencies inputs (env) override the defaults" || fail "guide env"
run_args DOCS_TOKEN=good-token DOCS_SOURCE_KEY=rd-flag DOCS_VERSION=1.0.0 -- --readme alt-README.md --dependencies=alt-deps.json \
  && [ "$(last '.body.dependencies[0].name')" = redis ] && pass "--readme and --dependencies flags" || fail "guide flags"
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=rd-none DOCS_VERSION=1.0.0 DOCS_README=none DOCS_DEPENDENCIES=none \
  && [ "$(last '.body | has("guide") or has("dependencies")')" = false ] && pass "readme / dependencies none: nothing sent" || fail "guide none"
run DOCS_DRY_RUN=true DOCS_SOURCE_KEY=rd-dry DOCS_VERSION=1.0.0 && grep -q "5 README section(s) from README.md" "$WORK/stdout" \
  && grep -q '"heading": "Use cases"' "$WORK/stdout" && ! grep -q 'A demo service' "$WORK/stdout" \
  && grep -q "dependencies from docs/dependencies.json" "$WORK/stdout" && pass "dry run lists the sections, not their text" || fail "guide dry run"

printf '# Demo\n\n## Changelog\n\nx\n' > README.md
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=rd-nosec DOCS_VERSION=1.0.0 DOCS_DEPENDENCIES=none \
  && [ "$(last '.body | has("guide")')" = false ] && pass "README with no D2 section: no guide sent" || fail "no sections"
if run DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 DOCS_README=missing.md; then fail "missing README should fail"; else grep -q "README not found" "$WORK/stderr" && pass "missing README" || fail "missing README message"; fi
if run DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 DOCS_DEPENDENCIES=missing.json; then fail "missing manifest should fail"; else grep -q "dependency manifest not found" "$WORK/stderr" && pass "missing dependency manifest" || fail "missing manifest message"; fi
for bad in '"x"' '3' 'not json'; do
  echo "$bad" > bad-deps.json
  if run DOCS_TOKEN=good-token DOCS_VERSION=1.0.0 DOCS_DEPENDENCIES=bad-deps.json; then fail "bad manifest $bad should fail"; else grep -q "must be a JSON object or array" "$WORK/stderr" && pass "bad dependency manifest refused: $bad" || fail "bad manifest message: $bad"; fi
done
rm -r docs README.md alt-README.md alt-deps.json bad-deps.json
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=rd-absent DOCS_VERSION=1.0.0 && [ "$(last '.body | has("guide") or has("dependencies")')" = false ] \
  && pass "no README.md or docs/dependencies.json: nothing sent" || fail "no guide files"

rm package.json
if run DOCS_TOKEN=good-token; then fail "no key should fail"; else grep -q "source-key is required" "$WORK/stderr" && pass "no package.json: key required" || fail "key message"; fi
run DOCS_TOKEN=good-token DOCS_SOURCE_KEY=spec-only DOCS_REF_NAME=main && [ "$(output version)" = 0.9.0 ] \
  && pass "no package.json: version from info.version" || fail "info.version default"
if run_args DOCS_TOKEN=good-token DOCS_SOURCE_KEY=gql-nover DOCS_REF_NAME=main -- --graphql schema.graphql; then fail "graphql with no version should fail"; else grep -q "version is required" "$WORK/stderr" && pass "no package.json, GraphQL: version required" || fail "graphql version message"; fi

# Notify (language-repositories-0 3.3): repository_dispatch to the listed repos on a new version.
NOTIFY="DOCS_NOTIFY_API=http://127.0.0.1:$PORT"
echo '{"name":"@agrippa-io/node-notify","version":"7.0.0"}' > package.json
run DOCS_TOKEN=good-token DOCS_REF_NAME=main "$NOTIFY" DOCS_NOTIFY_TOKEN=gh-token DOCS_NOTIFY_REPOS="acme/sdk-a, acme/sdk-b" \
  && [ "$(output outcome)" = created ] \
  && [ "$(grep -c '"dispatch"' "$LOG")" = 2 ] \
  && grep '"dispatch"' "$LOG" | head -1 | jq -e '.path == "/repos/acme/sdk-a/dispatches" and .auth == "Bearer gh-token" and .dispatch.event_type == "docs-version-published" and .dispatch.client_payload == {source: "node-notify", version: "7.0.0"}' > /dev/null \
  && pass "created: dispatch sent to each repo with source and version" || fail "notify created"

before=$(grep -c '"dispatch"' "$LOG")
run DOCS_TOKEN=good-token DOCS_REF_NAME=main "$NOTIFY" DOCS_NOTIFY_TOKEN=gh-token DOCS_NOTIFY_REPOS=acme/sdk-a && [ "$(output outcome)" = unchanged ] \
  && [ "$(grep -c '"dispatch"' "$LOG")" = "$before" ] && pass "unchanged (200): nothing dispatched" || fail "notify unchanged"

run DOCS_TOKEN=good-token DOCS_VERSION=7.1.0 "$NOTIFY" DOCS_NOTIFY_TOKEN=gh-token DOCS_NOTIFY_REPOS="acme/missing acme/sdk-c" \
  && [ "$(output outcome)" = created ] && grep -q "dispatch to acme/missing answered 404" "$WORK/stdout" \
  && grep -q "sent docs-version-published for node-notify@7.1.0 to acme/sdk-c" "$WORK/stdout" \
  && pass "a failed dispatch warns, the rest still go, the step passes" || fail "notify failure"

before=$(grep -c '"dispatch"' "$LOG")
run DOCS_TOKEN=good-token DOCS_VERSION=7.2.0 "$NOTIFY" DOCS_NOTIFY_REPOS=acme/sdk-a && [ "$(output outcome)" = created ] \
  && grep -q "notify-token is empty" "$WORK/stdout" && [ "$(grep -c '"dispatch"' "$LOG")" = "$before" ] \
  && pass "notify-repos without a token: warning, nothing sent" || fail "notify no token"

run DOCS_TOKEN=good-token DOCS_VERSION=7.3.0 "$NOTIFY" DOCS_NOTIFY_TOKEN=gh-token && [ "$(grep -c '"dispatch"' "$LOG")" = "$before" ] \
  && pass "no notify-repos: nothing sent" || fail "notify unset"
rm package.json

echo
[ "$fails" -eq 0 ] && echo "publish-docs: all tests passed" || { echo "publish-docs: $fails failed"; exit 1; }
