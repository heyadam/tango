# Design system libraries

Tango opens an editable `.tangolibrary` package for each design system. Its components are ordinary Tango views and patches. The built-in [iOS library](https://github.com/heyadam/tango-ios/tree/main/iOS.tangolibrary) uses the same file format as a team library. This implements the component and distribution workflows in [§7.3](../tango-product-spec.md#73-reusable-visual-and-behavioral-components) and [§7.10](../tango-product-spec.md#710-distributable-systems).

## Browse a library

Choose **Component → Manage Design Systems…** and select a library in the sidebar. Search by group, name, description or type. For example, try `template sheet`. Click a result to preview it and inspect its inputs and outputs. In the editor, press **⌥Space** to find and insert the component.

Turn off **Show in component pickers** to hide the library and pause automatic checks. Existing instances continue to work. Removing a GitHub connection also removes its cached copy and saved token after confirmation.

## Install from a link

Open the **Install in Tango** badge in a library README. Allow the browser to open Tango, or click **Open in Tango** if it does not open automatically. If you need the app, the page links to the latest Mac release. Use a build that supports library links.

Check the owner, repository, branch, package path and commit before choosing **Install Library**. The preview downloads the package at that commit. Canceling leaves your library list unchanged. If the repository is private, enter a read-only GitHub token in Tango and retry. Never put a token in a link.

Opening a link for a registered source selects it and checks for updates. The **Automatically sync with GitHub** switch controls background checks independently of visibility. Keep it off to check manually. Updates to individual prototypes always require review.

## Start with iOS

The [official iOS repository](https://github.com/heyadam/tango-ios) supplies updates to the bundled library. To publish a team library, choose **Use this template**, clone your new repository and run `python3 start.py "Market" your-team/market` once. The script creates an independent library and rewrites the README badge for your repository. Commit the new package and README to main. A fork without new IDs still represents the original library.

To start locally instead, follow these steps.


1. Open **Component → Manage Design Systems…**. Select **iOS** and click **Duplicate Library…**. Save the copy as `Market.tangolibrary`. Tango registers it on this Mac and opens the editable copy.
2. In the Views sidebar, find **Components** and edit Button. Change a Component Input default or adjust the spring that animates a press. Editing an example instance on the screen affects only that example.
3. Save. In Design Systems, select Market and click **Reload Library**. In a prototype, search for Button in the Patch Library. Insert both iOS and Market versions and compare them in the Viewer.
4. To start empty, use **+ → Create Design System…**. Select sibling views in the new document and choose **Component → Create Component from Selection**. Build the public interface with Component Input and Component Output patches.

A duplicate owns its components. Tango assigns new library and definition IDs and remaps the example instances, nested references and groups. A Git checkout retains the existing IDs. Use Duplicate Library to create an independent design system. Renaming a folder in Finder leaves its identity unchanged.

## Share with a team

Commit the entire package to GitHub. After linking it, use **Share Library** in the manager to copy an install link, a Markdown README badge or the repository URL. Links contain the public location fields only. For private projects, share them only with people who may see the repository name and path.

Choose how this Mac gets changes.

- **Add Local Library…** selects a package on disk. Use **Open in Tango** to author changes, save them and commit through your Git client. Use **Reload Library** after a pull. **Locate…** reconnects a moved checkout.
- **Link GitHub Repository…** switches a registered local library to automatic downloads after you push it. Tango checks that the GitHub package has the same library ID and leaves the local files untouched.
- **+ → Connect GitHub Repository…** adds a library directly from GitHub. Paste a GitHub folder link into Repository to fill the three fields, or enter the owner/repository, branch and package path relative to the repository root, such as `Design/Market.tangolibrary`. Check the split if the branch includes a slash. Entering that branch before pasting also works. For a private repository, select **Use an access token** and provide a GitHub token with read access to repository contents. The token stays in the Mac Keychain. This connection downloads a copy. To contribute changes, edit a local checkout.

With automatic sync on, Tango checks enabled GitHub libraries at launch and every 15 minutes. **Check for Updates** checks immediately. Each download reads the [branch reference](https://docs.github.com/en/rest/git/refs#get-a-reference) once, then fetches every file at that commit. A validated package replaces the previous cache under Application Support/Tango/DesignSystems. Connection failures leave the last good library usable. Removing a subscription deletes its cache and saved token. Removing a local library leaves the original file on disk.

## Update a prototype

A refreshed library supplies new components. Tango keeps each definition already adopted by a prototype until you choose **Update Available…** and **Apply Update**. Reusing a component already in the file uses its current document definition. The Component menu, design system manager and selected component’s Inspector provide access to review. **Later** leaves the update available.

If a new component or template depends on a definition with a pending update, Tango opens review before inserting it. Choose **Later** to leave the prototype untouched, or apply the update and insert again. You can still insert an existing component at the version already in the prototype.

Review lists the changed definitions and their uses. Private dependencies copied from a team library receive updates through that library, even when only the dependency changed. They stay hidden in the picker. Applying the update changes that prototype in one undo step. Instance IDs, placements, overrides and cables stay in place. A changed shared Button reaches every use, including uses inside Cart Row. Other open prototypes can stay on the older Button. A prototype shared as a `.tangoz` plays without a checkout or a GitHub connection.

Tango blocks a batch when a definition has local edits, a component disappears or a published port becomes incompatible. Keep the existing copy or resolve the conflict in the source or document and review again. Older prototypes lack a baseline, so review warns that replacement could overwrite local edits. Template insertion copies editable views, including any nested component uses. Updating a library leaves those ordinary views alone.

## Package layout

The 256 MB limit includes the encoded JSON and all assets. Tango checks this before saving and when loading a library. Images, videos and sounds supplied by a Component Input default wired to the corresponding media port travel with the component. Tango also follows those inputs through nested instances and copies files supplied by overrides. Ordinary text that matches a filename stays unchanged. A file name collision keeps the prototype’s original file and renames the imported asset and its references.

| File | Purpose |
| --- | --- |
| `library.json` | Format, library ID, name, ordered groups, component IDs, template roots and asset names |
| `components/<UUID>.json` | One definition per component, stable across name changes |
| `workspace.json` | Editable example screen, template views and graph |
| `tokens.json` | Literal Broadcast names and values keyed by patch ID |
| `assets/` | Images, sounds, movies and other local resources |

Use a Broadcast in the library workspace with a literal value and a matching Receive inside a component to share a token. A matching Broadcast in the component or its closest enclosing component has priority. Each Receive carries the library default for offline playback. Change the token in the source and reload to offer the revised definitions.

## Link handling

The native link is `tango://install?repo=heyadam/tango-ios&branch=main&path=iOS.tangolibrary`. Omit the branch for main. Encode each query value separately. Only repo, branch and path are accepted. The [GitHub Pages installer](../Integrations/pages/install/index.html) receives these fields in the URL fragment and opens the custom scheme. Its source is the contents of `Integrations/pages/` published at the root of the `gh-pages` branch. Deploy only those files, leaving the app and credentials out of the site.

## Maintenance

Follow [Refreshing the offline snapshot](ios-shelf-and-player.md#refreshing-the-offline-snapshot) to pin a new version of the official library.

- [PaperModel](../Sources/PaperModel/DesignSystem.swift) owns package validation, duplication and encoding. [PaperGallery](../Sources/PaperGallery/Library/ComponentLibrary.swift) builds the shelf and templates from the saved document. Preserve the [shipped IDs](../Tests/Fixtures/library/ids.json) when editing iOS.
- [DesignSystems](../Sources/PaperEditor/DesignSystems.swift) keeps the Mac’s registrations and snapshots. [GitHubLibrary](../Sources/PaperEditor/GitHubLibrary.swift) handles pinned reads. [LibraryUpdates](../Sources/PaperEditor/LibraryUpdates.swift) compares the imported and local fingerprints, stages dependencies and resolves asset name collisions.
- The picker, menus, assistant and MCP use library names to disambiguate entries. Use `Market/Button` or `iOS/Button` when two libraries supply Button. The assistant can insert a template with `iOS/Sheet`.
- Run `swift test --filter 'DesignSystemTests|LibraryIDTests|LibraryQATests|LibraryTemplateTests|ExtensionComponentTests'`. The GitHub tests use simulated responses. To check the UI, duplicate iOS, edit a component, reload it and apply the update to only one of two open prototypes. Verify undo and offline playback.
