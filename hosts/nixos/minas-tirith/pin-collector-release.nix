{
  # Enabled: the migration/bucket-init Job runs and the API and model Deployments
  # each carry one replica. The legacy Compose state was restored beforehand under
  # separate authority: the PostgreSQL dump reproduced all 52 tables with an
  # identical row inventory at Alembic head 20260720_0031, and legacy MinIO held a
  # single bucket with zero objects, so the Job's bootstrap creates it. The stopped
  # Compose containers and their volumes are retained, not deleted.
  #
  # Release 3bc054c2 (release 13, 2026-12-27; the owner's "yes do it all"): PinCollector #590 to #601 on top of
  # d39de436. Using scan photos for training, adding photos to the catalog and sharing where pins were found each need a
  # yes from the collector now; no answer counts as no, whatever the old switches said. Only the next iPhone build asks,
  # so until it is out nobody can say yes and all three stop. Deleting an account also clears its ID and typed words
  # from votes, reports and checks, and a photo removed from My Pins is deleted at once (retried every five minutes).
  # Two audits' security and data fixes; whole boards need Plus, which everybody has while plus_beta_open is on. The
  # privacy and terms pages are dated 27 December 2026. trainingPull = true: the export leaves out scans from people who
  # weren't asked, so the training pull runs every night. No other setting, no ConfigMap or secret change. FOUR
  # PRODUCTION MIGRATIONS: 20261226_photoask01 (from 20261213_usual01), 20261227_kept01, 20261227_sightask01,
  # 20261227_removed01; no row lost, rehearsed on a copy of production. ⛔ Rollback is not image-only: the API's init
  # check refuses d39de436's image on the new database, so `alembic downgrade 20261213_usual01` (with this image) comes
  # first. It refuses once anybody has answered one of the questions; from then on, fix forward. It also deletes for good
  # what only this release keeps: the nameless votes, reports and checks of accounts deleted since. Never let d39de436
  # run on the new layout: once an account that reported something is deleted, its catalog pages answer 500. Revert
  # trainingPull with the pins: d39de436's export doesn't leave anybody out. The model image is the live one plus one
  # layer with the one changed file (art_verify/1/verify.py opens only JPEG, PNG and WebP); requirements unchanged, so
  # nothing was rebuilt. Published by hand on nardol; both revision labels and the API's .build-sha verified.
  #
  # Release d39de436 (release 12, 2026-12-24; the owner's "yes do it all"): PinCollector #489 to #589 on top of
  # d40abb98. Server side it is a cleanup with no change meant for anyone using it: the stores' in-memory twins are
  # retired (they served tests and local runs only; production is PostgreSQL), and app/storage/postgres.py and
  # app/domain/schemas.py are split into modules, their old names re-exported. The rest is the iPhone app, tests,
  # tools and docs. /openapi.json is identical to d40abb98's. No migration (the head stays 20261213_usual01), no
  # setting, no ConfigMap change (parksTrading and peopleFlagsMinCollectors below are untouched), no secret change.
  # Rollback is image-only: the previous generation, then revert this pin. The model image is the live base relabelled
  # (model-service/, seed-data/ and .dockerignore unchanged since d40abb98; RootFS matches). Published by hand on
  # nardol; both revision labels and the API's .build-sha verified.
  #
  # Release d40abb98 (release 11, 2026-12-20; the owner's "go for it all"): PinCollector #482 to #488 on top of
  # 67d8c342. The only server change is #485: the privacy page's trading-spot paragraph adds that a spot placed on the
  # map by hand sends the chosen point, rounded to about 10 metres, not where the phone is; both legal pages are dated
  # 20 December 2026. The rest (#482, #483, #484, #486, #487, #488) is the iPhone app only. No migration (the head
  # stays 20261213_usual01), no setting, no ConfigMap change (parksTrading and peopleFlagsMinCollectors below are
  # untouched), no secret change. Rollback is image-only: the previous generation, then revert this pin. The model
  # image is the live base relabelled (model-service/, seed-data/ and .dockerignore unchanged since 67d8c342; RootFS
  # matches). Published by hand on nardol; both revision labels and the API's .build-sha verified.
  #
  # Release 67d8c342 (release 10, 2026-12-14; the owner's "lets do the release"): PinCollector #466 to #481 on top of
  # 30b4ab94: the parks trading map (#467 to #481; #481 is app only, #466 tests only). Six new trading features (trade
  # reports in shops and hotels, board pictures, trading spots, people flags by land, the usual hours), each OFF by the
  # app's defaults: their per-resort settings are empty and none is set here, so the new reads answer "off" and reports
  # sent while off are discarded, not stored. Live whatever the settings: the privacy page's new trading paragraphs and
  # both legal pages dated 13 December 2026; Still here/Gone keeps the word others were shown until a change's delay
  # passes (#474); Undo takes undoes_at; the sightings reads take window=month; three more passes on the existing prune
  # loop (trades with spots, board pictures, the usual hours: marks over 35 days are deleted); new SHOP_TRADE rate
  # limits; the admin's Trading spots page; 23 Walt Disney World hotels in places.json. No ConfigMap change, no secret
  # change, no new CronJob; giftLists stays unset. SEVEN PRODUCTION MIGRATIONS, one transaction (20261212_thumbs02 to
  # 20261213_usual01): shoptrade01, hoteltrade01, boardpic01, spots01, shownword01, people01, usual01. Four new tables
  # (shop_trade_reports, board_pictures, trade_spots, usual_marks), three nullable columns and a check on the existing
  # sighting_answers (shownword01), widened checks; no backfill, and no lock_timeout set (unlike release 9's), so
  # shownword01's ALTER waits behind any open transaction on sighting_answers. Rollback is not image-only: the API's
  # init check (alembic current --check-heads) refuses 30b4ab94's image on a usual01 database, so `alembic
  # downgrade 20261212_thumbs02` (with this image) comes first; nothing refuses it, and it drops the four tables and
  # the kept shown words, deleting hotel, spot and trivia/lanyard rows on the way. The model image is the live base
  # relabelled (model-service/, seed-data/ and .dockerignore unchanged since 30b4ab94; RootFS matches). Published by
  # hand on nardol; both revision labels and the API's .build-sha verified.
  #
  # Release 30b4ab94 (release 9, 2026-12-12; the owner's "go ahead and do 1-3"): PinCollector #451 to #465 on top of
  # 4960370f: the photos plan (#455 to #465) and the Mac's search-fill tools (#451, #452, #453; not in the image).
  # Thumbnails (#462, #463, #464): every picture gets a 384 px WebP thumbnail beside it, a ThumbHash preview and its
  # size in pixels; the API makes them for new pictures by itself (a background loop, first run 60 s after start, then
  # every 15 s, pictures made in the last hour; settings picture_thumbs_interval_seconds 15 and
  # picture_thumbs_recent_seconds 3600, code defaults, nothing set here), and responses send them by reference
  # (catalog-media/<id>/thumb, release-art/<id>/thumb), served exactly when the picture is. Existing pictures (about
  # 2,540) get theirs only from the operator-run fill job (`python -m app.maintenance.fill_picture_thumbs`, a dry run
  # unless --write), a production write that needs its own go after this deploy. Community photos (#460): Prefer votes
  # and taking one back, Add yours, Remove my photo and asking a reviewer to remove a pin's only photo; a removed
  # photo's files are deleted, at once or by a second background loop every people_reports_sweep_interval_seconds (300,
  # the default), unless a report or flag still holds it (no row is removed that way before this deploy). Your photos
  # offered to the catalog (#459) and backs (#457) while "Share my pin photos" is on; the privacy and terms pages dated
  # 12 December 2026; no disabled reason sent to collectors (#461). No ConfigMap change; giftLists stays unset. THREE
  # PRODUCTION MIGRATIONS, one transaction: 20261211_mediacut01 (from 20261130_gift01;
  # collection_item_media.cutout_image_uri), 20261212_thumbs01 (sixteen thumbnail columns on catalog_media and
  # collection_item_media) and 20261212_thumbs02 (four on pin_releases), all nullable with no default (no row
  # rewritten), each under a 5 s lock_timeout. Rollback is not image-only: the API's init check (alembic current
  # --check-heads) refuses 4960370f's image on a thumbs02 database, so `alembic downgrade 20261130_gift01` (with this
  # image) comes first; nothing refuses it, and it drops the 21 columns with what they hold (thumbnail addresses,
  # previews and sizes, and Your photos' cutout references; the files stay in storage). The model image is the live base
  # relabelled (model-service/, seed-data/ and .dockerignore unchanged since 4960370f; RootFS matches). Published by
  # hand on nardol; both revision labels and the API's .build-sha verified.
  #
  # Release 4960370f (release 8, 2026-12-01; the owner's "go ahead and do both fix and deploy"): PinCollector #450 only,
  # on top of bfa849f9. Sheet-panel links: an operator, by kubectl exec in the API Pod (`python -m
  # app.maintenance.sheet_panel_links lend|give-back`), can lend one pin's panel crop of a stored release sheet through
  # the existing short-lived /l/<token>.jpg link (at most 5 minutes, at most 20 a call, a box at most a quarter of the
  # sheet, never the whole sheet), for the fingerprint backfill's Lens searches. Nothing in the app links to it, nothing
  # runs it by itself, and lending in production waits for the owner to accept ADR 0022's proposed amendment. No
  # migration (the head stays 20261130_gift01), no new setting, no ConfigMap change; giftLists stays unset. Rollback is
  # image-only: the previous generation, then a revert. The model image is the live base relabelled (model-service/,
  # seed-data/ and .dockerignore unchanged since bfa849f9; RootFS matches). Published by hand on nardol; both revision
  # labels and the API's .build-sha verified.
  #
  # Release bfa849f9 (release 7, 2026-12-01; the owner's "Go for it do it all"): PinCollector #432 to #449, 18 PRs and
  # 94 commits on top of eeb2f7e8. Gift lists (#434, with #437's Share wish list in the app): a collector's private link
  # to their wish list, where givers mark the pins they're getting, behind a new setting, gift_lists_enabled, that stays
  # off here (giftLists is unset): /me/gift-list answers 404 (401 signed out), every /w/ page the same 404, and the
  # privacy page doesn't mention them. The look-alike family (#447, not gated): POST /recognitions/embedding reads 25
  # matches deep and adds lookalike_family, and check pack entries carry their family; the pack's fingerprint format
  # moves to 2, so every app downloads its pack again once. Diagnostics reports accept the system's visual search
  # (#449: scan kind visual_search, how it ended and the standing of the pin it named, never which pin). The rest is the
  # app (#436, #437, #439, #440, #441, #444, #445, #446), the Mac's search-fill tools (#432, #433, #435, #443, #448), an
  # eval fix (#438) and ADR amendments (#442, owner-approved 2026-12-01: private training on release art and kept search
  # photos; nothing in this image changes because of them). ONE PRODUCTION MIGRATION, 20261130_gift01 (from
  # 20261126_fpreview01): two new tables, gift_lists and gift_claims, and an index, additive, under a 5 s lock_timeout.
  # Rollback is not image-only: the API's init check (alembic current --check-heads) refuses eeb2f7e8's image on a
  # gift01 database, so `alembic downgrade 20261126_fpreview01` (with this image) comes first; nothing refuses it, and
  # it drops both tables with their rows (none while gift lists are off). The model image is the live base relabelled
  # (model-service/, seed-data/ and .dockerignore unchanged since eeb2f7e8; RootFS matches). Published by hand on
  # nardol; both revision labels and the API's .build-sha verified.
  #
  # Release eeb2f7e8 (release 6, 2026-11-28): PinCollector #430 and #429, 22 commits on top of e2c5cf9d (with #431, iOS
  # only, also in the range). The search fill's fingerprint backfill (#430): `app.maintenance.search_backfill export`, a
  # read-only export of the pins with no searchable picture for the Mac's tools/search_fill, and single-source review
  # batches in `app.maintenance.search_vectors ingest` (single-source pins a person reviewed one by one, with that
  # review's note; shown on Catalog > Search fingerprints). #430 also changes whose thumbnails may become fingerprints
  # (owner-approved, ADR 0021 and 0022 as amended 2026-11-26): ingest now accepts thumbnails whose result is on
  # Instagram, Facebook, Threads, Reddit or TikTok in ordinary batches (e2c5cf9d refused them), each platform counted as
  # its own source group, the runner cutting them to the pin and dropping any cut that shows a face; their link is kept
  # only for a takedown (`search_vectors purge --site`). Discovery's trial (#429): `app.maintenance.search_discovery
  # export`, read-only. No new settings; search vectors stay behind their switch. ONE PRODUCTION MIGRATION,
  # 20261126_fpreview01 (from 20261124_autotick01): two columns on search_vector_batches (one with a constant default,
  # so no row is rewritten) and one check, additive, under a 5 s lock_timeout. Rollback is not image-only: the API's
  # init check (alembic current --check-heads) refuses e2c5cf9d's image on an fpreview01 database, so `alembic downgrade
  # 20261124_autotick01` (with this image) comes first, and it refuses while a single-source review batch holds any
  # search vector (purge that batch's vectors first). Vectors from those five platforms survive the downgrade and a
  # rollback, and e2c5cf9d counts them once released; `search_vectors purge --site <platform> --write` removes them if
  # e2c5cf9d's rule must hold again, a production write that needs its own go. The model image is the live base
  # relabelled (model-service/, seed-data/ and .dockerignore unchanged since e2c5cf9d; RootFS matches). Published by
  # hand on nardol; both revision labels and the API's .build-sha verified.
  #
  # Release e2c5cf9d (release 5; the owner's "go for it all with your recs", 2026-11-26): PinCollector #422, #423,
  # #425, #427, #426 and #428, 76 commits on top of 2cbfc18d (with #421, the Mac art job, and #424, iOS only, already on
  # master). The asking-price due list's art arm for art-only release pins (#422; asking ingest stays off). Search
  # fingerprints as add-time suggestions, never a block (#423; behind the search-vector switch, off). The Mac art job's
  # resumable archive runs, placement recovery and mask repair (#425, which also changes the server's sheet reads: a
  # panel caption guard and matching by edition and price, so nightly and "Read again" reads cut and place art
  # differently from this deploy on; #421's sheet_art_place.py too), and re-checking live panel art:
  # `app.maintenance.sheet_art export --live`, and import entries that replace or remove a row's live art, guarded on
  # the art it was exported with (#427). The copy check against sheet art (#426): the release_art_copy_vectors index,
  # app.maintenance.art_copy_vectors, the reviewer's art-duplicates route and the add's "looks like release art"
  # suggestion, behind a new setting, art_copy_check_enabled, which this manifest doesn't set (off). Auto-ticking a
  # sheet pin's first photo (#428): it runs only with the copy check on, and its own switch starts off. TWO PRODUCTION
  # MIGRATIONS, one transaction: 20261124_artcopy01 (from 20261122_askprice01; one new table) and 20261124_autotick01
  # (two new tables), both additive, each under a 5 s lock_timeout. Rollback is not image-only: the API's init check
  # refuses 2cbfc18d's image on an autotick01 database, so `alembic downgrade 20261122_askprice01` (with this image)
  # comes first; nothing refuses it, and it drops the copy vectors and the auto-tick record. The MODEL IMAGE IS REBUILT
  # (#426's art_verify Triton model, DISK + LightGlue): every requirement pinned exactly (the live image's versions plus
  # kornia 0.8.2, kornia_rs 0.1.9 and opencv-python-headless 4.11.0.86), the Triton 24.10 base by digest, the weights by
  # sha256; an in-image self-test (CPU) passed on a build of this tree. Published by hand on nardol; both revision
  # labels and the API's .build-sha verified.
  #
  # Release 2cbfc18d (the owner's "go for it", 2026-11-22): PinCollector #412, #415, #418, #420, #417 and #419, 56
  # commits on top of 2b421049. Search prices (#412): source "search", a retail priority where sheets win, and
  # `standing` and `month_only` in the prices answer; search retail is behind a new setting, search_retail_enabled,
  # which this manifest doesn't set (off). Search fingerprints (#415): origin "search" pin images with provenance, one
  # switch (off), batch release and undo, Catalog > Search fingerprints, app.maintenance.search_vectors. Asking-price
  # ingest (#418, with #420's set-mates and caps): a runner token, the /admin/api/prices/asking/* routes (401 without
  # it), Catalog > Search prices and the asking-ingest switch (off). Whole-sheet and Paris art cutting, "Cut art again",
  # app.maintenance.recut_sheet_art and app.maintenance.sheet_art (#417). An unknown or "other" resort no longer
  # matches any resort in the duplicate guard, and the reviewer API refuses such links (#419). THREE PRODUCTION
  # MIGRATIONS, one transaction: 20261122_searchprice01 (from 20261122_review01; widens the price source check, two
  # nullable columns, two checks), 20261122_searchvec01 (three new tables) and 20261122_askprice01 (five new tables),
  # all additive, each under a 5 s lock_timeout. Rollback is not image-only: the API's init check refuses 2b421049's
  # image on an askprice01 database, so `alembic downgrade 20261122_review01` (with this image) comes first, and it
  # refuses while any asking-price batch, search vector or search price is stored. The model image is the live base
  # relabelled (model-service/, seed-data/ and .dockerignore unchanged since 2b421049; RootFS matches). Published by
  # hand on nardol; both revision labels and the API's .build-sha verified.
  #
  # Release 2b421049 (the owner's "Sounds good", 2026-11-22): PinCollector #413 and #416, 25 commits on top of 180f158f
  # (the rest of the range is iOS only, #411, and docs, #414). The agent sheet reviewer (#413): a reviewer service
  # account that acts only through a token an admin makes on Release settings, the /admin/api/releases/review/* JSON
  # API (bearer token, 401 without one), each decision's provenance, batch undo, and the admin page
  # /admin/ui/releases/reviewer. Paris posters flag only a doubtful shop or price (#416), and
  # app.maintenance.recheck_sheets puts today's checks on sheets read before (a dry run unless --write; run once, by
  # hand, after this release). No new settings. ONE PRODUCTION MIGRATION, 20261122_review01 (from 20261122_archive01):
  # additive, three new tables (reviewer tokens, review batches, review decisions; foreign keys to users), no existing
  # column or constraint changed, under a 5 s lock_timeout. Rollback is not image-only: the API's init check (alembic current --check-heads) refuses 180f158f's
  # image on a review01 database, so `alembic downgrade 20261122_archive01` (with this image) comes first, and it
  # refuses once any reviewer batch is recorded. The model image is the live base relabelled (model-service/,
  # seed-data/ and .dockerignore unchanged since 180f158f; RootFS matches). Published by hand on nardol; both revision
  # labels and the API's .build-sha verified.
  #
  # Release 180f158f (the owner's "Yes to all", 2026-11-22): PinCollector #410, 12 commits on top of 0f1c7d3c (the rest
  # of the range is iOS only, #409). Archive sheet import: the admin's Archive page files sheets in bulk (the
  # app.maintenance.file_release_sheets CLI does the same from a folder), archive mode for months before the release
  # window, a duplicate guard, one bulk approval at a time checked under each row's lock, and sheet reads that take
  # turns across pods (advisory locks). Pins with no picture are listed in browse after the pictured ones and in set
  # lists, but not in New in the catalog (ADR 0020, amended 2026-11-22). No new settings. ONE PRODUCTION MIGRATION,
  # 20261122_archive01 (from 20261121_parks01): additive, it adds sheet provenance (owner_supplied, dpb_stamp),
  # release_month_only, duplicate_cleared_at and price month_only, with two CHECKs that read only the new columns,
  # under a 5 s lock_timeout. Rollback is not image-only: the API's init check (alembic current --check-heads) refuses
  # 0f1c7d3c's image on an archive01 database, so `alembic downgrade 20261121_parks01` (with this image) comes first,
  # and it refuses once any sheet is marked owner-supplied or stamped, or any release row or price is month-only. The
  # model image is the live base relabelled (model-service/, seed-data/ and .dockerignore unchanged since 0f1c7d3c;
  # RootFS matches). Published by hand on nardol; both revision labels and the API's .build-sha verified.
  #
  # Release 0f1c7d3c (the owner's "go for it all", 2026-11-21): PinCollector #402 to #408, 28 commits on top of
  # b963c92e (#403 is docs and #405 iOS only). International parks (#404): Disneyland Paris, Tokyo, Hong Kong and
  # Shanghai (resort codes dlp, tdr, hkdl and shdr) with their currencies, a `parks` filter on GET /releases (an
  # unknown code is a 422 unknown_park; without it, the US parks as before), followed parks on /me/profile and English
  # names. The server knows the four resorts and their 181 shops (shared/places/places.json, read from the image) before
  # the app build that names them ships, and My Pins items carry pin_released_at (#407). The sheet reader reads older
  # US layouts and the Paris posters whole (#406), panel reads ask for 1 MP and whole sheets 4 MP per request (#408),
  # and its prompt examples are made-up numbers, so a copied one is caught (#402). No new settings. ONE PRODUCTION
  # MIGRATION, 20261121_parks01 (from 20261116_dbidx01): additive, it widens six CHECKs and adds three nullable
  # columns under a 5 s lock_timeout. Rollback is not image-only: the API's init check (alembic current --check-heads)
  # refuses b963c92e's image on a parks01 database, so `alembic downgrade 20261116_dbidx01` (with this image) comes
  # first, and it refuses once any international row, English name or followed park is stored. The model image is the
  # live base relabelled (model-service/, seed-data/ and .dockerignore unchanged since b963c92e; RootFS matches).
  # Published by hand on nardol; both revision labels and the API's .build-sha verified.
  #
  # Sheets' reader on edoras (the owner's "use edoras for now" and, for its address, "sounds okay", 2026-11-18):
  # config only, no new images; the pins below stay b963c92e's. nardol's GPU now runs another project, so sheets fell
  # back to Tesseract. The manifest points both ConfigMaps (Read again in the API, the nightly import job) at edoras's
  # Qwen3.5-9B at its Tailscale address, http://100.80.226.32:8000/v1, model "default", no key; edoras's
  # `tailscale serve --tcp=8000` forwards it to vLLM's loopback port, so edoras switches first. The address rather
  # than the MagicDNS name keeps the tailnet's name out of this public repository. Temporary: edoras isn't at its
  # permanent location yet, and nardol at http://100.66.174.88:8000/v1 is the fallback. The API restarts onto it
  # through its release-reader annotation, and the migration Job reruns because the API ConfigMap is in its name
  # (idempotent; head stays 20261116_dbidx01).
  #
  # Release b963c92e (the owner's go for this server release, 2026-11-18): PinCollector #396, #399 and #400, 23
  # commits on top of a2fc18d2 (the rest of the range is iOS only, #401, and docs, #395, #397 and #398, none of them
  # under backend/). Suggest details keeps eBay results like any other site, and Google's /goto links and eBay's
  # ebay.us shortener are dropped as links we can't check, like the other redirects and shorteners (#396). The
  # release-sheet and news feeds go out as a generic client, httpx's own default user agent, not a named one (#399,
  # ADR 0021). Each sheet row gets its own art: one picture per row, chosen for the whole panel at once by distance from
  # the row's item-number or edition line, and a row holding art that a row left without could have had is flagged
  # for a check (#400, app/catalog/release_sheet_placement.py). Backend code only: no migration (head stays
  # 20261116_dbidx01), no new settings, and #400's flag is a new message under the existing "art" key, so an
  # image-only rollback to a2fc18d2 is safe. The model image is the live base relabelled (model-service/, seed-data/
  # and .dockerignore unchanged since a2fc18d2; RootFS matches). Published by hand on nardol; both revision labels and
  # the API's .build-sha verified.
  #
  # Release a2fc18d2 (the owner's go for this server release, 2026-11-17): PinCollector #387 and #390, 32 commits on
  # top of 442db6b7 (the rest of the range is iOS only: #388, #389, #391, #392 and #393, none under backend/).
  # POST /diagnostics/app's own body cap goes from 64 to 128 KiB (#387); the edge adds no lower limit, since the
  # pin-collector route has no buffering middleware (traefik-routes/catalog.nix). App diagnostics keep and show what
  # the phone was doing during a Neural Engine load (CPU, memory, camera, cores, Low Power Mode) and the build's steps
  # after it (#390), in the report JSON; the admin Phones page shows them. Backend code only: no migration (head stays
  # 20261116_dbidx01), no new settings, so an image-only rollback to 442db6b7 is safe (its report models ignore the new
  # keys). The model image is the live base relabelled (model-service/, seed-data/ and .dockerignore unchanged since
  # 442db6b7; RootFS matches). Published by hand on nardol; both revision labels and the API's .build-sha verified.
  #
  # Release 442db6b7 (the owner's go for the server PRs, 2026-11-17): PinCollector #377, #378, #376, #371 and #373, 99
  # commits on top of 2748c28 (the rest of the range is iOS, model tooling and docs: #350, #352, #356, #370, #379-#386,
  # none under backend/). The server's heuristic and rembg pin cutouts retired (#377; seven pin_cutout_* tuning
  # settings go, none set here; PIN_COLLECTOR_PIN_CUTOUT_BACKEND stays, disabled here); the Releases workbench reads
  # the catalog once per page (#378); the import's look-alike words come from a letter-pair index (#376); My Pins
  # finds a response's image strings by a per-class plan (#371); check-pack answers If-None-Match from row versions,
  # its look-alikes kept current off the request path (#373). Backend code only: no migration (head stays
  # 20261116_dbidx01), no new settings, so an image-only rollback to 2748c28 is safe. The model image is the live base
  # relabelled (model-service/, seed-data/ and .dockerignore unchanged since 2748c28; RootFS matches). Published by
  # hand on nardol; both revision labels and the API's .build-sha verified.
  #
  # Release 2748c28 (the owner's "bundle it then", 2026-11-16): PinCollector #353-#369 and #372-#375, 135 commits on
  # top of 97b3ded. DINOv3 8-bit's server half (#353): a second on-device contract, dinov3b-norm-v3, beside v2 (v2
  # untouched for builds <= 8), with sibling copies so each fleet sees the other's new pins, an off switch
  # (PIN_COLLECTOR_DISABLED_EMBEDDING_CONTRACTS, unset here) and the refingerprint tooling. Two additive migrations,
  # chained, each under lock_timeout 5s: 20261116_embcopy01 (pin_embeddings.copied_from, nullable FK) and
  # 20261116_dbidx01 (five lookup indexes from the query audit). The query audit's fixes (#361 Catalog Reports by id,
  # #363 batched catalog reads, #368 admin posts off the event loop, #369 grouped batch writes, #364 the re-enable
  # 500), single-threaded BLAS in the API image (#375), app diagnostics' new scan and model-load fields (#354, #355).
  # Production-like settings now require PIN_COLLECTOR_STORAGE_BACKEND=postgres, which every manifest here sets. No
  # new settings. The model image is the live base relabelled (model-service/, seed-data/ and .dockerignore unchanged
  # since 97b3ded; RootFS matches). Published by hand on nardol; both revision labels and the API's .build-sha
  # verified.
  #
  # Release 97b3ded (the owner's "do your recommendations", 2026-11-15): PinCollector #338 on top of d818ec8. The news
  # import joins the same story from two sites whatever kind each was given (the trial kept WDWNT's and BlogMickey's
  # passholder-merchandise story twice: one read as a release, one as an event). Backend code only: no migration, no new
  # settings. The model image is the live base relabelled (RootFS matches). Published by hand on nardol; both revision
  # labels and the API's .build-sha verified.
  #
  # Release d818ec8 (the owner's "go for it" to this release, 2026-11-15): PinCollector PRs 321-337. The news import
  # (#327-#330): migration 20261112_news01 (additive: feed fields on home_news, nullable or defaulted; the
  # news_sources, news_dropped_items and news_import_runs tables; the import's master switch, off), the admin News
  # page with each source's robots and terms check, the run and the trial harness. newsImport is set (the owner's
  # choice), so the news-import CronJob (#172) runs every 3 hours and reads nothing while the master switch is off
  # and no source is on. Home's cards (#326, #329, #331, #336) read existing routes. The rest is
  # app-only (#334 warm-up marks, #337 board list) or tests and debug tooling (#321, #335). No new settings. The model
  # image is the live base relabelled (model-service/, seed-data/ and .dockerignore unchanged since caf6fa0; RootFS
  # matches). Published by hand on nardol; both revision labels and the API's .build-sha verified.
  #
  # Release caf6fa0 (the owner's approval of the build-5 critical path, 2026-11-13): PinCollector PRs 312-333 that
  # touch the server. Crash diagnostics (#324): app diagnostics accept MetricKit crash/hang/CPU/disk entries, exit
  # counts by reason and a killed-scan summary, kept in the report JSON (no migration); POST /diagnostics/app gets its
  # own 64 KiB body cap; the admin Phones page shows Crash / Killed scan lines; the privacy page's app-diagnostics
  # sentence names them. The board-scan start marker (#332): one additive migration, 20261112_scanphase01, widens
  # ck_board_scan_exits_phase for the new phases start and waiting_for_scanner (runs under lock_timeout 5s); build 5
  # needs it before it ships, since the old enum answers 422. Home's newest pins (#325: /catalog/pins?cutout=true,
  # catalog_new on /releases), the app-storage breakdown in diagnostics (#319), approving a release row links both
  # resorts' pins (#320). No new settings. The model image is the live base relabelled (model-service/, seed-data/ and
  # .dockerignore unchanged since a13a993; RootFS matches). Published by hand on nardol; both revision labels verified.
  #
  # Release a13a993 (the owner's "deploy all u got my okay", 2026-11-12): PinCollector PRs 299-315. In-app feedback
  # (POST /feedback, signed in or out; an admin Feedback inbox under Community; answers emailed through Resend as
  # support@, no notification email); park sightings only at shops that sell pins (brand stores and food stands never
  # report, World of Disney at Disney Springs and EPCOT's pin kiosks added, shop names fixed), the store menu's private
  # correction labels, and "Still here?" / "Gone" answers; the public pages' favicon and apple-touch-icon (the
  # Starlight icon). Three additive migrations, chained: 20261112_feedback01 (feedback_messages, feedback_replies),
  # 20261112_stillhere01 (sighting_answers) and 20261112_sightlabel01 (sighting_labels); an older image's migration Job
  # wouldn't know the new head, so a rollback is a fix forward or an explicit downgrade. No new settings (the two new
  # ones default). The privacy page gains the feedback, Still here and correction-label sentences. The model image is
  # the live base relabelled (model-service/, seed-data/ and .dockerignore unchanged since 8adcac7; RootFS matches).
  # Published by hand on nardol; both revision labels and the API's baked build fingerprint were verified before rollout.
  #
  # Release 8adcac7 (the owner's "deploy backend", 2026-11-12): PinCollector PRs 286, 287, 290, 292 and 293. Monthly
  # sheets read with prompt v3 ("N Pins On A Card" stays in names; printed series positions always filled; tuned on
  # nardol's Qwen3.5-9B). A public landing page at / with a Smart App Banner that stays off until an App Store id is set
  # (none yet, so it says "coming soon"), and versioned static files served immutable. Photo screening: catalog photos
  # checked with OpenAI moderation (off until photoChecks after the dry run), People reports flags, reviewers can turn
  # accounts off. The admin and server say PinStellation. One additive migration, 20261112_screen01 (catalog_media
  # check columns, a check constraint, a partial index, account disabling); an older image's migration Job wouldn't
  # know the new head, so a rollback is a fix forward or an explicit downgrade. The model image is the live base
  # relabelled (model-service/, seed-data/ and .dockerignore unchanged since 8c61999; RootFS matches). Published by
  # hand on nardol; both revision labels and the API's baked build fingerprint were verified before rollout.
  #
  # Release 8c61999 (the owner's "ok for ghcr" and "you can merge anything you got", 2026-11-11): PinCollector PRs
  # 280-284. The app becomes PinStellation: bundle id app.pinstellation (Sign in with Apple audience and APNs topic
  # defaults follow, so builds still carrying io.saldivar.pincollector or app.pincollector lose Sign in with Apple), and
  # every collector-visible "PinCollector" in public pages, legal pages and emails reads PinStellation. Price history:
  # an append-only price log fed by release-sheet retail prices, set and mystery-box prices kept whole, "Sold new" per
  # series, wave and pin (Hidden Disney seeded as never sold), and an admin's original price recorded too. Two additive
  # migrations: 20261111_price01 (pin_price_observations + flags) and 20261111_price02 (set members, catalog_set_sale
  # with its Hidden Disney seed); an older image's migration Job wouldn't know the new head, so a rollback is a fix
  # forward or an explicit downgrade. The manifest also gains PIN_COLLECTOR_SUPPORT_EMAIL. The model image is the live
  # base relabelled (model-service/, seed-data/ and .dockerignore unchanged since ee447d2; RootFS matches). Published
  # by hand on nardol; both revision labels and the API's baked build fingerprint were verified before rollout.
  #
  # Release ee447d2 (the owner's "start immediate testing and deployment" for SearchApi, 2026-11-11): PinCollector PRs
  # 278 and 279. Suggest details' outside lookups give the provider a short-lived unlisted link to the cutout (90 s by
  # default, at most 300) instead of uploading it; SearchApi joins SerpApi as a provider, with the admin choosing the
  # order and a fallback; each lookup records its search and reader seconds and which provider answered. The privacy
  # page says so (owner-approved wording). Two additive migrations: 20261110_lookup01 (detail_lookups timing columns,
  # detail_lookup_pictures) and 20261110_lookup02 (provider CHECKs widened to searchapi, fallback_provider,
  # searchapi_searches). An older image's migration Job wouldn't know the new head, so a rollback is a fix forward or an
  # explicit downgrade. SearchApi stays unusable until its key is mounted (a separate nixos-config change). The model
  # image is the live base relabelled (RootFS matches). Published by hand on nardol; both revision labels and the API's
  # baked build fingerprint were verified before rollout.
  #
  # Release b3662f2 (the owner's "yeah" to building and shipping sheet reader v2, 2026-11-10): PinCollector PR 277. Monthly
  # sheets: each panel is sent alone (other panels' headings blanked) with its own heading's date, a new prompt, whole-dollar
  # prices, UPC check digits on item numbers, the passholder or Magic Key mark found on the image, one bad panel no
  # longer drops the vision reader, and "Read again" no longer duplicates or merges rows; plus a bigger-art viewer on the
  # release workbench. Scored 693/693 on four November sheets (681 before). No migrations and no schema change, so an
  # image-only rollback to 2185cdd is safe. The model image is the live base relabelled (model-service/ and seed-data/
  # unchanged; RootFS matches). Published by hand on nardol; both revision labels and the API's baked build fingerprint
  # were verified before rollout.
  #
  # Release 2185cdd (the owner's "add nardol as an endpoint ... then run it" and "do everything you need",
  # 2026-11-10): PinCollector PRs 275 and 276, monthly release sheets can have their own vision reader. The manifest
  # points both ConfigMaps (Read again in the API, the nightly import job) at nardol's inference server at its
  # Tailscale address, http://100.66.174.88:8000/v1, model "default", no key (not 10.0.0.118: these Pods run on minas,
  # where 10.0.0.0/20 is the other site's LAN). Suggest details keeps inference.orleans.io. The API takes plain http
  # only to a private or Tailscale IP and never sends a key over http. No migrations and no schema change, so an
  # image-only rollback to 377df45 is safe (that image ignores the two new settings). The model image is
  # the live base relabelled (model-service/ and seed-data/ unchanged; RootFS matches the live image's). Published by
  # hand on nardol; both revision labels and the API's baked build fingerprint were verified before rollout.
  #
  # Release 377df45 (the owner's "go for it", 2026-11-10): admin follow-ups, PinCollector PRs 271-274. SerpApi
  # searches this month (a monthly tally and an on-click check of SerpApi's account), "Run import now" with a table
  # of import runs (the nightly job writes its runs too), each release row's box on its sheet, and one admin page
  # context. Three additive migrations: 20261109_serpapi01 (detail_lookup_months), 20261109_imports01
  # (release_import_runs) and 20261110_sheetbox01 (pin_releases.sheet_box, nullable). An older image's migration Job
  # wouldn't know the new head, so a rollback is a fix forward or an explicit downgrade. The manifest now sets the
  # release feed source in the API's config too, so "Run import now" reads the same feed as the nightly job. The
  # model image is the live base relabelled (model-service/ and seed-data/ unchanged; RootFS matches). Published by
  # hand on nardol; both revision labels and the API's baked build fingerprint were verified before rollout.
  #
  # Release d003c9b (the owner's "go for it, do all your recs", 2026-11-09): the admin redesign, PRs 265-270. A
  # sidebar with counts and a Today page, the release workbench and settings, the catalog table with its drawer and bulk
  # edits, the review queues as workbenches, Suggestions as switches, find from anywhere, a phone layout, and the last
  # f-string admin page retired (Pico removed). The admin UI plus the server code behind it (the two readings of a
  # disputed sheet field kept in the row's flags JSON, hiding a single release row, the catalog's batched reads). No
  # migrations and no schema change, so an image-only rollback to 6053fd1 is safe. The model image is the live 6053fd1 model image's base with only its
  # revision label set to d003c9b (model-service/, seed-data/ and .dockerignore unchanged; RootFS matches the live
  # image's). Published by hand on nardol like 6053fd1; both revision labels and the API's baked build fingerprint
  # were verified before rollout. No gate changes.
  #
  # Earlier, still in force:
  # Release 6053fd1: PRs 256 (the app's "Found on" field removed), 257, 259 and 261 (monthly release sheets:
  # migrations 20261109_release01 to release03, the Releases admin page, public GET /releases, sheets read by the
  # reader's vision model with Tesseract as cross-check and fallback, Disney's art on release rows behind its own
  # switch, first real photos of a release pin held for an admin), 258, 260, 262 and 263 (the app's Home tab,
  # releases, cards and Your 2026 in pins) and 264 (sheet panels padded for the vision reader). The three migrations
  # only add tables and columns. An older image's migration Job wouldn't know the new head, so a rollback is a fix
  # forward or an explicit downgrade, not an image swap. Published by hand, not by the publish-images workflow
  # (GitHub Actions minutes are spent): buildx on nardol, linux/amd64. The API image was built from the archived tree
  # of 6053fd1, with provenance and SBOM. The model image is the live 4794a66 model image's base with only its
  # revision label set to 6053fd1, without a provenance attestation: model-service/, seed-data/ and .dockerignore are
  # byte-identical between 4794a66 and 6053fd1, and its RootFS matches the live image's. Both OCI revision labels and
  # the API's baked build fingerprint (read from the built image) were verified before rollout.
  #
  # releaseImport goes on in this release (the owner's "yes turn it on, and run it", 2026-11-09): it unsuspends the
  # release-import CronJob. The job fetches from the feed only while the fetch switch at /admin/ui/releases is on;
  # release art stays off there. Nothing it reads is public until an admin approves it. Rollback: turn the fetch
  # switch off (no deploy), or set releaseImport back to false.
  #
  # Step 3 keys (since 2026-11-06, the owner's "lets do step 3"): suggestDetailsKeys mounts SerpApi's key and the
  # reader gateway's own key from secrets/pin-collector.yaml into the API's runtime Secret. Mounting turns nothing on
  # by itself: outside lookups start only when an admin picks SerpApi and Qwen at /admin/ui/suggestions. Rollback:
  # pick "Our catalog only" there (no deploy), or set this back to false.
  staged = true;
  enabled = true;
  registryPullSecretReady = true;
  # true holds the API Deployment at zero replicas (storage cutover; see
  # docs/runbooks/minas-tirith/pin-collector-garage.md). Everything else stays up.
  apiMaintenance = false;
  # Feature gates (docs/runbooks/minas-tirith/pin-collector.md, "Enabling a release").
  notificationSender = true;
  collectorPages = true;
  # Deploy 4 of 4: stardust and Plus on for everyone during the beta (the owner's go,
  # 2026-10-27), after the refresh Job completed and its report was read. Plus is free to
  # join while plus_beta_open stays at its default (true). The conversion Job is removed.
  stardust = true;
  plus = true;
  # Suggest details' outside lookups (PinCollector Step 3): mounts SerpApi's, SearchApi's and the
  # reader's keys into the API. Set it in the release that first pins an image with Step 3, after
  # all three keys are in secrets/pin-collector.yaml (docs/runbooks/minas-tirith/pin-collector.md;
  # SearchApi's since PinCollector #279). The keys alone turn nothing on: the admin chooses the
  # provider (SearchApi or SerpApi) and Qwen at /admin/ui/suggestions.
  suggestDetailsKeys = true;
  # PinCollector's monthly release sheets: unsuspends the release-import CronJob. Needs suggestDetailsKeys (the
  # reader's key). The feed fetch has its own switch at /admin/ui/releases (docs/runbooks/minas-tirith/pin-collector.md).
  releaseImport = true;
  # Home's Pin news from publishers' feeds: unsuspends the news-import CronJob (every 3 hours). Needs suggestDetailsKeys
  # (the reader's key). It reads nothing until the master switch at /admin/ui/releases/news is on, and a source can't be
  # switched on before its robots and terms check is written down (docs/runbooks/minas-tirith/pin-collector.md).
  # Rollback: the master switch, or set this back to false.
  newsImport = true;
  # The nightly training pull: only with an image that leaves out scans nobody agreed to (20249fac on).
  trainingPull = true;
  # Account mail (password reset codes): mounts Resend's key into the API and sends from
  # PinStellation <no-reply@pinstellation.com>, the domain verified in Resend. The key has Sending
  # access to pinstellation.com only. Needs resend_api_key in secrets/pin-collector.yaml first
  # (docs/runbooks/minas-tirith/pin-collector.md). Rollback: set this back to false; reset codes then
  # answer "unavailable", as before.
  accountMail = true;
  # Sign in with Apple's key (.p8): mounts it into the API with team N449SAELDJ and appleKeyId, so
  # the server keeps Apple refresh tokens and revokes them on account deletion. Sign-in works without
  # it. The owner made the key (Key ID LBD48KD2N3, app.pinstellation) and added apple_sign_in_key to
  # secrets/pin-collector.yaml on 2026-11-11. Rollback: set this back to false; sign-in keeps working.
  appleSignInKey = true;
  appleKeyId = "LBD48KD2N3";
  # Photo screening (PinCollector #290), OpenAI's moderation check of catalog photos, in three steps.
  # photoScreeningKey mounts openai_api_key (a restricted key in its own OpenAI project, with a spend
  # cap; the owner added it on 2026-11-12) into the API alone, so the owner can dry-run the catalog in
  # the API Pod (python -m app.maintenance.check_catalog_photos, which writes nothing). The key alone
  # checks no photo, though the privacy page names OpenAI from then on. photoChecks turns the check on
  # for everyone after that dry run; the contract refuses it without the key. peopleReportsAlert mounts
  # the Healthchecks ping URL of "PinCollector people reports"; the contract refuses it until
  # people_reports_alert_url is in secrets/pin-collector.yaml. Rollback: set each back to false.
  # Dry run 2026-11-12 on release 8adcac7 (through the container's entrypoint): 150 of 150 catalog
  # photos checked, 0 would be flagged, 0 unreadable; highest score violence 0.43. Checks on.
  photoScreeningKey = true;
  photoChecks = true;
  peopleReportsAlert = false;
  # Parks trading (PinCollector #467 to #480, in images from 67d8c342 on): each feature's resorts, set as
  # PIN_COLLECTOR_<FEATURE>_RESORTS in the API ConfigMap; the API Pod's pin-collector.saldivar.io/parks-trading
  # annotation names them, so a change rolls the API. Absent or empty, a feature is off everywhere (the app's
  # default). Every feature but shops is on only where shops is on too; Tokyo (tdr) never takes part, so the
  # contract refuses it. On 2026-12-14 the owner turned all six on for Walt Disney World and Disneyland at once,
  # for the internal testers ("I would like all those straight away"); Paris, Hong Kong and Shanghai stay off.
  # Every limit keeps its default. Rollback: remove parksTrading (or empty a list) and deploy; reports already
  # stored stay, unshown while off.
  parksTrading = {
    shops = [
      "wdw"
      "dlr"
    ];
    hotels = [
      "wdw"
      "dlr"
    ];
    boardPictures = [
      "wdw"
      "dlr"
    ];
    spots = [
      "wdw"
      "dlr"
    ];
    peopleFlags = [
      "wdw"
      "dlr"
    ];
    usualTimes = [
      "wdw"
      "dlr"
    ];
  };
  # TEMPORARY, for the internal test only (the owner, 2026-12-14: "yeah do that"): people flags show in a park once
  # ONE account has sent a sighting, an answer, a trade report or a board picture there in the last 14 days (the
  # count is cached about 10 minutes per API process). The app's default is 20. Restore it (delete this line; 20 is
  # the default) before outside testers join. While people flags are gated off in a park, usual times' lands stay
  # empty there too.
  peopleFlagsMinCollectors = 1;
  gitRevision = "3bc054c2f2026183ac9df5734f26bc660d5fb0b9";
  apiImage = "ghcr.io/edgarsaldivar/pin-collector-api@sha256:ee9ea4a53f928722bee3c31ecc8d7227a5c20c0b85a1ab043fbd87c8332a47a4";
  apiImageRevision = "3bc054c2f2026183ac9df5734f26bc660d5fb0b9";
  modelImage = "ghcr.io/edgarsaldivar/pin-collector-model-service@sha256:e4c9323f5c1161cceae4d56192d5178277849e95a7df41d871c989f770f8f0e8";
  modelImageRevision = "3bc054c2f2026183ac9df5734f26bc660d5fb0b9";
}
