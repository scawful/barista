# Oracle ROM library

The Oracle dock group opens the ROM library. Search by build, proposal title, author, or SHA-256. **Show in Files** selects the actual file in Barista Files. **Folder** opens its parent independently of the Barista Files URL handler. The native gallery uses the same verified images.

The catalog follows the Oracle binding in `~/.config/barista/oracle.json`. The editor base comes from the bound project descriptor. The main-test label follows the pinned ROM. Staged beta labels such as **OoS-b68.1** require a matching release or build-receipt hash. Several paths may contain the same bytes.

**Download proposal** saves a named `.yazeproposal` document for the proposal revision on the card. Open the file in Finder or Downloads to review it in Yaze. A copy is also available in the project's **Yaze Proposals** folder. Yaze checks the offer's current revision. Download a fresh document after a re-offer. **Show document in Files** selects the named copy in Barista Files.

For a queued Workbench draft, open **Proposals** in the Oracle project, select the title from the card and choose **More → Compare ROMs**. A private-ROM offer has **Compare ROMs** as its primary action. For a handoff outside the inbox, expand **Compare in Yaze** to copy the verified **Baseline ROM** and **Private ROM** paths into **Add private ROM…**. Select the applicable changes and use **Save merged copy…** to export a separate file.

## Sources and refresh

1. Staged beta manifests live in the bound test build’s sibling `oracle-beta-*` folders. Each beta’s patched ROM is checked against its recorded digest.
2. Project proposal titles, revision hashes, review state and agent credit come from the project’s configured proposal queue. An **Approved for merge** or **Approval withdrawn** label comes from the queue’s adjacent `proposal-merge-decisions.json` and must match the kind, ID, revision number and SHA-256. The card shows the latest decision for those exact bytes. Approval records an endorsement. Actual ROM differences appear separately on the card. Proposal artwork is checked against the selected revision’s image index. A matching candidate and baseline are marked byte-for-byte equal, even when the proposal describes new art.
3. `data/oracle_rom_sources.json` links additional private ROMs to owner handoffs. The `rom` and `baseline` paths resolve under the bound repository’s sibling scratch directory and `receipt` under its configured evidence directory. Set exact SHA-256 values. An optional `preview` names a digest-bound PNG in `scratch` or `evidence`. An optional decimal `room` identifies a representative room for a real render. A changed private file loses its former art and compare instructions until the owner updates the receipt.
4. Opening the library takes one read-only live Yaze snapshot. The helper compares an active session’s in-memory hash to its disk file when available. The latest beta, editor base, main test and specifically identified private rooms get cached artwork rendered by the bound z3ed against temporary verified copies.

Run `python3 scripts/oracle_rom_library.py --open` for the dashboard’s [ROM Library](http://127.0.0.1:55260/roms) with a local-file fallback when the dashboard is unavailable, `--gallery` for native image viewing, or `--json` for a machine-readable listing. With no option, the command writes the local page and prints its path. Cache files live under `~/Library/Caches/Barista/Oracle ROM library`. There is no timer or background inventory scan.
