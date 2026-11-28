# Metadata modules

The E-Hentai and JMComic adapters are independent JavaScript modules. The app
downloads the requested adapter on first use, checks its SHA-256 against the
repository index, and keeps the verified version in local storage. Installed
versions continue working when the repository is unavailable. Saved comic
metadata and cached covers are stored separately from the adapters.

Each module defines `globalThis.MetadataModule` with two synchronous functions.
Every invocation receives a fresh JavaScript runtime.

```js
buildRequest({ operation, reference, config })
// -> { method, url, body?, referer? }

parseResponse({ operation, reference, config, text })
// -> { title, authors, tags, description?, pageCount?, coverUrl? }
// -> { connected: true } for a successful connection check
// -> { error: "A documented, fixed error message." }
```

`operation` is `fetch` for one explicit comic or `probe` for a connection check.
`reference` contains the validated string ID, optional E-Hentai gallery token,
and canonical source URL. `config` contains `ehApiUrl`, `jmBaseUrl` and
`jmCoverBaseUrl`. IDs stay as strings throughout execution. E-Hentai request
bodies preserve the original decimal ID digits. Optional page counts are
positive decimal strings so the host can parse them without JavaScript integer
rounding.

The host provides four pure-data helpers.

- `MetadataHost.decodeJson(text)` decodes JSON and preserves integers outside
  JavaScript's safe range as decimal strings.
- `MetadataHost.decodeEntities(text)` decodes HTML entities and normalizes
  whitespace.
- `MetadataHost.decodeBase64(text)` strictly decodes Base64 and UTF-8.
- `MetadataHost.selectHtml(text, selector)` returns matching elements as
  objects containing their raw `text` and `attributes`.

Modules have no direct network, file, account, cookie, clipboard or UI access.
The host checks the returned request, performs the limited request using the
app's HTTP proxy, and supplies the response text. It also validates result
types, IDs and cover addresses. Cover download and caching remain in the app.
JMComic only decodes the known static Base64 wrapper and parses its HTML;
scripts found in a website response are never evaluated.

`index.json` identifies the adapter version, host API version, immutable script
URL and expected SHA-256. A module update must change the index only after the
script is committed and its hash is calculated. The updater verifies a new
download before replacing the local file.

JMComic's field selectors and static wrapper support are adapted from
JMComic-Crawler-Python v2.7.10. The full MIT notice is in
[`third_party_notices/jmcomic_metadata.txt`](../third_party_notices/jmcomic_metadata.txt).
