# Changelog

## [1.12.0](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.11.1...v1.12.0) (2027-01-01)


### Features

* schedule per-camera patrol preset orders ([#62](https://github.com/iceteaSA/unifi-ptz-better-patrol/issues/62)) ([9ef1d7b](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/9ef1d7b2d372e6941092a23d877c16e23506392c))

## [1.11.1](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.11.0...v1.11.1) (2026-12-28)


### Bug Fixes

* stop the camera after auto-tracking is turned off ([#60](https://github.com/iceteaSA/unifi-ptz-better-patrol/issues/60)) ([04b7295](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/04b7295d7350880d3a1da0b65bc98819734fbf40))

## [1.11.0](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.10.3...v1.11.0) (2026-12-28)


### Features

* camera lease for an external tracker ([#58](https://github.com/iceteaSA/unifi-ptz-better-patrol/issues/58)) ([049bb2b](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/049bb2bd076c5b79e0834711b39bc621b21fb819))

## [1.10.3](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.10.2...v1.10.3) (2026-12-27)


### Bug Fixes

* name skipped cameras and limit offline log lines ([#56](https://github.com/iceteaSA/unifi-ptz-better-patrol/issues/56)) ([91a22e7](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/91a22e79ffcbbaed0377a00ba9c8cf9bc2803af9))

## [1.10.2](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.10.1...v1.10.2) (2026-12-27)


### Bug Fixes

* keep log lines out of captured API data ([#54](https://github.com/iceteaSA/unifi-ptz-better-patrol/issues/54)) ([d012483](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/d01248344a9ad4afbb0239406338138a00fb5340))

## [1.10.1](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.10.0...v1.10.1) (2026-12-27)


### Bug Fixes

* one login at start and a shared login limit ([#52](https://github.com/iceteaSA/unifi-ptz-better-patrol/issues/52)) ([a4558dd](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/a4558dd9b5212dac4806407421dcac7a1379abcd))

## [1.10.0](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.9.4...v1.10.0) (2026-12-26)


### Features

* keep patrol running unattended and record each camera's last move ([#50](https://github.com/iceteaSA/unifi-ptz-better-patrol/issues/50)) ([a16343f](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/a16343f9936a801faa16bc6882c43f70333ebec3))

## [1.9.4](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.9.3...v1.9.4) (2026-12-05)


### Bug Fixes

* release patrol from a stale Protect smart flag ([#48](https://github.com/iceteaSA/unifi-ptz-better-patrol/issues/48)) ([d610a78](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/d610a78b6a21de9caa0890451063d236211932b9))

## [1.9.3](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.9.2...v1.9.3) (2026-12-01)


### Bug Fixes

* extend the manual hold while the camera keeps moving ([#46](https://github.com/iceteaSA/unifi-ptz-better-patrol/issues/46)) ([2a15eea](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/2a15eeae11ca97617f32f332faa4ef752f0f4427))

## [1.9.2](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.9.1...v1.9.2) (2026-12-01)


### Bug Fixes

* include pan in the goto envelope ([#44](https://github.com/iceteaSA/unifi-ptz-better-patrol/issues/44)) ([ce7c3ad](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/ce7c3ad3cfa8d26b2a26df694bf8bdbbf8e39017))

## [1.9.1](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.9.0...v1.9.1) (2026-11-30)


### Bug Fixes

* stop goto re-issues against another controller and decide nadir hand-offs on the steepest sample ([#42](https://github.com/iceteaSA/unifi-ptz-better-patrol/issues/42)) ([dfaba4f](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/dfaba4fbb427c2ab08e6323d4a8010b9ab00f9e0))

## [1.9.0](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.8.0...v1.9.0) (2026-11-27)


### Features

* hand off a pole crossing to a sector preset ([b90a1e2](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/b90a1e2260ed6b147c0844fa1e92dcd603e2f2e5))
* hand off a pole crossing to a sector preset ([fd047d7](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/fd047d7373d29781353a5c4ff55b2944b5554df1))
* sample PTZ position after tracking for nadir hand-off ([8abe883](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/8abe883ab175f246e6a5937dd12b17e52ab2a0a0))


### Tests

* pin the nadir cutoff clear when a pre-empting cue expires ([c0e759f](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/c0e759f334e0a8a36a6af96ea5255e60de581099))

## [1.8.0](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.7.0...v1.8.0) (2026-11-25)


### Features

* cue arbitration by current presence, pre-emption and own-event hold ([ab8d8dc](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/ab8d8dc0a4c8b171231e4829b75d08f2ca775a47))
* let a newer cue pre-empt a cue hold ([40b0af6](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/40b0af694e066b4d03afbbc3d3dfd29dc78f9335))
* log cue skip reasons at debug level ([1c9f6a7](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/1c9f6a759fc09cb106b76e8870b34216e6a615e3))
* match cue zones by current presence in every poll ([3056a0c](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/3056a0c9d42916764e85dc35fab5b5b11e067c5c))


### Bug Fixes

* check the camera position again after an own-event hold ([631fc29](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/631fc29ed9bb73c298e16e09f1ac05b590012bb6))
* clear the cue hold when a pre-empting cue expires ([37d1dcb](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/37d1dcb784411bc9ca6b53393713ebc5794da59f))
* do not re-issue a goto while the PTZ has its own smart event ([bb3daa2](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/bb3daa21d5363d9550c308fffc1ef453d28c53e5))
* hold the current slot for a cue that targets it ([43e4d72](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/43e4d72f05770845025877c58111b286e85f6da8))
* keep goto state when an already-there cue is dropped ([f623c41](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/f623c41475e2c4adb5221de53fc69a7384d786ca))
* keep own smart events in view for 120 s ([b6ede66](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/b6ede666d47e772fcdc79e3805153cbd03393a6d))


### Documentation

* bring the README up to date for 1.7.0 ([95613ed](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/95613ed57f40d6dfe369f5af3d7bf95394fd548d))
* bring the README up to date for 1.7.0 ([8b2fd95](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/8b2fd957a0e82ef5abe0048981bdc1116712048c))

## [1.7.0](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.6.1...v1.7.0) (2026-11-23)


### Features

* re-acquire a lost track from cue cameras ([7465bde](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/7465bdecb81b1976eed79d29267c4cdf1ab178df))
* re-acquire a lost track from cue cameras ([f4ccdbf](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/f4ccdbf3dd77dc185008695c13c0571620b7d772))


### Bug Fixes

* ignore cue zones with status none ([a384572](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/a3845728ea3a84a100ced68b381de6f572b3e14e))
* name rate-limited logins ([402004a](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/402004a5e786c263837bbf5ad5a723510d4b482c))
* skip cue zone values that are not objects ([23fc16d](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/23fc16de62fa39533900243a66cac5d459c4b993))


### Documentation

* list the AI PTZ Industrial as a tested camera ([67068b1](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/67068b179bdb91e42f5ae779440f6a1fd13665b3))
* list the AI PTZ Industrial as a tested camera ([0ae96fe](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/0ae96fe7c4191fe2054f8dec8df690541f1ee910))
* list the re-acquire match rules ([86b174c](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/86b174cd98de05d1ec04f6db1bd1319cd14e49df))

## [1.6.1](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.6.0...v1.6.1) (2026-11-19)


### Bug Fixes

* diagnose login failures and close remaining secret paths ([8214be0](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/8214be023689c8f72f6ec7e33008fe13d5dc6b13))
* keep logs, large JSON and session secrets working safely ([9a0889f](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/9a0889f550383cb99495bac7cf12cef4bdec5f91))
* keep the session token and password off command lines ([71c9a53](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/71c9a535e412e05a43daf6af009130238f766d36))
* pass large JSON to jq through stdin or files ([9b8e12d](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/9b8e12d28ac7687419f170ce01e95423ae34ac91))
* stop journald dropping daemon logs after 10,000 lines a day ([e5e3f3a](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/e5e3f3a0e73c9df1829fe4bcb53af6da8818ef17))


### Documentation

* update the config merge guidance for file inputs ([8becf56](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/8becf569e138cf46d0995cdadc421a4174667a5f))

## [1.6.0](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.5.0...v1.6.0) (2026-11-19)


### Features

* filter cues by smart detection zone ([ff0dc76](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/ff0dc7601903b4e05161ac6a64480f0bc368b3dd))
* filter cues by zone and log tracking-end positions ([7045a60](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/7045a60031cf7ea6381f6689d68aba6885acba1a))
* log the position where tracking ends ([6c0f578](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/6c0f57828fe98ef40cf1ff1d5e41388268eb7306))

## [1.5.0](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.4.2...v1.5.0) (2026-11-17)


### Features

* keep tracking holds open and cap motion-only holds ([57b32c6](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/57b32c6f310bc6c9a027106c54d4f2bb4804e224))
* keep tracking holds open and re-read cue event types ([f03fbde](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/f03fbde13a6e1209c0bce89d2acee09872d099e3))


### Bug Fixes

* re-read cue event types until the event fires a cue ([096f4f6](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/096f4f69f73a7c85e011a830f6e6ed9f3318e0c7))


### Documentation

* align the README config example ([3c087bd](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/3c087bddee31cd9b6e3caff28fbe12401273d9bf))

## [1.4.2](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.4.1...v1.4.2) (2026-11-15)


### Bug Fixes

* end a manual hold when the camera returns to its HomeView ([4c3ccff](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/4c3ccff88f07df06e4d7e5aa03995df4a1f2a112))
* end a manual hold when the camera returns to its HomeView ([3f614de](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/3f614dedfba2e61eab6a694d535e5a3ff40d7345))


### Documentation

* state that a Home press also ends a manual hold ([f8a8579](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/f8a857958dd9a0855d5d814ab79588b678bce993))

## [1.4.1](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.4.0...v1.4.1) (2026-11-15)


### Bug Fixes

* bound repeated preset looks and document home-cue resume ([664f6c2](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/664f6c2a31577e3cfc1a1521445414def9abad01))
* clarify cue resume and avoid short or repeated preset looks ([8e3728c](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/8e3728c803dab092798fbd4e2f834fcdf1a5e34e))
* cue resume follow-ups and installer shell check ([43cb84f](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/43cb84f414820a623e08d00402205d314aefc7ea))
* refuse to run the installer without bash ([2450d74](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/2450d7461c993e73e8353e3a68967ab3c7fef200))

## [1.4.0](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.3.0...v1.4.0) (2026-11-15)


### Features

* cue a PTZ from fixed-camera smart detections ([5f1cc32](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/5f1cc32419cde140ee95a4fd426dc22dfaf5558f))
* cue a PTZ from fixed-camera smart detections ([d0822aa](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/d0822aa80b2a6b9df18c43f2ac28f749c41f7bda))


### Bug Fixes

* expire stale cues and report cue poll failures ([415adcb](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/415adcb8c32c752e2fee3db7a66df4ae0c7d27ca))
* treat a failed curl transfer as a failed request ([2f9ae64](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/2f9ae6404177852c564360c6ede8a9105eef6754))


### Documentation

* state webhook timestamp units and the first null slot ([#21](https://github.com/iceteaSA/unifi-ptz-better-patrol/issues/21)) ([953bb63](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/953bb635460eb293f92128050e09f5cf945f0798))

## [1.3.0](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.2.0...v1.3.0) (2026-11-12)


### Features

* configurable auto-tracking object types and zoom ([8ca0f06](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/8ca0f0630addb15ecda4b0d17223f41b27f2b2e9))
* post patrol status to a webhook ([4642811](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/4642811dc116ded7e0bbee1565680bebcbc6ac1a))
* tracking object types, tracking zoom, Home Assistant status webhook ([59ce372](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/59ce372fa1a0453e2e657ade95965abfb040a800))


### Bug Fixes

* keep the config private when an older installer upgrades ([715ba5a](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/715ba5ac5a69fd8774751184765f454e8c11480a))
* protect the webhook secret and config file ([9474961](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/9474961487da1a5e82896a1230c38ed43baee711))
* report the version when an older installer upgrades ([c901b9a](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/c901b9a1d6559e10a4bc7355b6085808245dfaf7))
* tighten tracking and status edge cases ([e71165d](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/e71165ddc5954f8d54350e3d231b9e267c193764))


### Documentation

* align batch 2 code and docs with project conventions ([41bbba3](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/41bbba343a649f27a07e10217ec13b44d976d8a2))


### Code Refactoring

* align field-report code with project conventions ([da57165](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/da57165974a3ee5379f052e2ddf035d115b2d2ce))

## [1.2.0](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.1.0...v1.2.0) (2026-11-12)


### Features

* add per-preset dwell times ([913a679](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/913a67903d1c8da5e58129594aab169cd92bae33))
* add pingpong patrol path ([8b487b8](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/8b487b8c5414822a2334279f8373846841d3b4e5))
* per-preset dwell, pingpong path, installed version, HomeView fix ([d17b885](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/d17b8859eb8ebf848e9807d41579f27d3d1f8793))
* record and log the installed version ([dbb9dc4](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/dbb9dc43bc38f2d683e47c78ae77a9713056b281))


### Bug Fixes

* clarify discovery output and warn on duplicate camera names ([218da65](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/218da65f3aa8d274a731be32919c6f33859429d3))
* do not treat a HomeView return as manual control ([e4bca0c](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/e4bca0c2bf13520e19fe137e456cf17ca453d1a9))
* harden install metadata and discovery parsing ([b5a63ef](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/b5a63ef3b797e0ea85d018a9f223bfdb5c67ee16))
* keep per-slot timing safe and document the new invariants ([11b76e9](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/11b76e9e1aa1ee440768d8839043dddba008d4dd))
* refresh renamed cameras and tag duplicate names ([8e7eac7](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/8e7eac7c2da6fdb36815e8d6c10ba599b38e3cd9))
* tag only duplicate camera names and keep discovery lines per camera ([3c0bc19](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/3c0bc19cb47caadf658076b00894225587030e20))
* write install-info before the service starts ([62ad720](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/62ad72032163c1ec73ffdea8203734c10209faa3))


### Documentation

* align AGENTS.md and the log sample with the new behaviour ([8f715a5](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/8f715a52c3be584c3fc1c38ebb8473245971001a))
* simplify the new configuration text ([77770f6](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/77770f649310a4036aaffab838112c2d7f02e518))


### Continuous Integration

* drop the release PR CI dispatch and document run approval ([#17](https://github.com/iceteaSA/unifi-ptz-better-patrol/issues/17)) ([c61700a](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/c61700a8f1f16ac621e5896c11eb3c9021643c74))
* run CI on release PRs and document the main rulesets ([#15](https://github.com/iceteaSA/unifi-ptz-better-patrol/issues/15)) ([6233a5e](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/6233a5e8f427d5efbcbfed4966816d7ff02591e6))

## [1.1.0](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.0.4...v1.1.0) (2026-11-06)


### Features

* add option to constrain patrol to a reduced window ([#12](https://github.com/iceteaSA/unifi-ptz-better-patrol/issues/12)) ([0474769](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/04747690f6664d43278555f9c203564e24175c72))


### Bug Fixes

* honour enabled:false in camera config ([a13ee64](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/a13ee6466307e28cef998029f56ecfb40caebdfe))


### Documentation

* correct the deploy list, boolean defaults and test guidance ([7ad95f0](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/7ad95f0d396ab0ced9a233d1850162df95795075))
* describe the test suite, CI gates and release assets ([93c5d45](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/93c5d4540913a0a8da36cdf1ace5dab66f27791a))


### Tests

* run the enabled tests through the patrol helper ([91c14c0](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/91c14c0d82d28881ef1c99ad3588a7b230d6f5bb))


### Continuous Integration

* gate releases on checks and attach release assets ([95c22dd](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/95c22dda48f23eda4ffe994e832aacf05cf7a745))
* list every documented commit type in release notes ([b73b80c](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/b73b80c7bd8a1031fdcb4a30967699214059bb36))
* run actionlint on the workflow files ([a6b105e](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/a6b105ec672195806b4824000d28ef15eb48711c))

## [1.0.4](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.0.3...v1.0.4) (2026-08-10)


### Bug Fixes

* classify off-target position as unacquired goto until the target is reached ([c2ef22d](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/c2ef22d31ad8919dacca1803269f7dfb394bb81c))

## [1.0.3](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.0.2...v1.0.3) (2026-08-09)


### Bug Fixes

* wait for the camera to settle before starting a patrol loop ([e43bd8d](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/e43bd8ddc772d69a68cdacc08699c5e809deab16))

## [1.0.2](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.0.1...v1.0.2) (2026-08-09)


### Bug Fixes

* detect a goto that was accepted but never executed ([3b8005e](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/3b8005e7cc459fa1ae342dab88207bc44287aef4))

## [1.0.1](https://github.com/iceteaSA/unifi-ptz-better-patrol/compare/v1.0.0...v1.0.1) (2026-08-09)


### Bug Fixes

* bound drift confirmation attempts ([81dd38f](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/81dd38f2b951a0337cee166415dd422e11ed3681))
* drop release-as pin so releases can advance past 1.0.0 ([295312e](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/295312e860dd03f712e3a69dcf541fecf910acfa))
* install install.sh so the boot hook can re-bootstrap ([df3765f](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/df3765f737510574c5ce1dcccde5d140f90228fc))
* require drift to persist across polls ([e088356](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/e0883565c97bae5f1a5a02c5af103c04bf0f017b))
* resample home baseline until position stabilizes ([f6ce34d](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/f6ce34d4b5987a864457e48b4997f3a709e68356))

## 1.0.0 (2026-08-09)


### Features

* add systemd sandboxing to the service unit ([f472d13](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/f472d139ae5ff49967b54c53e1105aea65f3d661))
* warn when installing from a non-default branch ([9d0ac2d](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/9d0ac2da6dacb37049d9c5be2e94b2d31ea9efb4))


### Bug Fixes

* add timeouts to all curl requests ([6aeded7](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/6aeded7f3a54b51353946e5ca76c331cc0abc366))
* force first release to 1.0.0 via release-as ([04fa21f](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/04fa21fcbc83a8e8f3c2cbf6b3440528ee3c10c8))
* gate manual control on live tracking state ([728d15d](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/728d15d43dc15e270a9d24d8e7ec99908abb4269))
* guard shutdown re-auth before tracking cleanup ([ff88130](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/ff88130457502befb4c90253ad8965e229558c7e))
* infer active tracking from smart detection when flags are absent ([4158ea2](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/4158ea2c7032618de0774d1e5db00786e58966ed))
* keep scheduled home retry state in patrol shell ([f94b1c0](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/f94b1c0e2373706c9bb3e9793187a412df4bc6c2))
* make retry failures visible to patrol loop ([90f733b](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/90f733b14e9c3615e1cf534ddf36764772645d88))
* preserve camera state fields when id is missing ([4e9d29d](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/4e9d29ddfb953bcf9e2733b0e96987d3b80a692c))
* report prolonged unreadable camera holds ([96bbe43](https://github.com/iceteaSA/unifi-ptz-better-patrol/commit/96bbe43b2d5a8b7817f0e5311ba45a08958d4e7f))

### Pre-existing functionality at 1.0.0

The daemon had been running in production for five months before its first
tagged release; the generated notes above cover only the changes made since
conventional commits were adopted. Baseline features:

- Motion-aware patrol with active dwell monitoring
- Manual-control detection and auto-tracking compatibility
- Dynamic auto-tracking, automatic setup, and camera discovery
- Per-camera overrides, schedules, parallel patrol loops, and configurable logs
- Retry and re-auth handling, graceful shutdown, and firmware-update survival
