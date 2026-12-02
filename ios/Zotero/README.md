# Zotero import on iPhone and iPad

Present `ZoteroBrowser` from an import screen. It offers local Files import immediately. Browsing the Zotero Web Library starts when the reader chooses to connect.

1. In Zotero, create a dedicated API key. Grant read access to the personal library, the group libraries you want, or both. Leave write, notes, and other unused permissions off.
2. Paste the key and choose **Connect**. Enable **Save in Keychain** first if you want to reuse it on this device. **Disconnect and Forget Key** clears the session and removes the stored key. Revoke the key in Zotero if you want to invalidate it there as well.
3. Browse a library or collection, open an item, then choose a stored attachment or an item or attachment link. **Load More Items** fetches the next page.
4. For linked local files, unsynced files, archived snapshots, or offline use, export the document to Files, return to the import screen, and choose **Import from Files**. Files import does not have Zotero item metadata. Links depend on what the host importer can read from the source site.

The browser uses the Zotero Web API in read-only mode. The Zotero desktop add-on handles writeback separately. This package does not write to Zotero or provide access to Zotero Desktop's local library.

## Host integration

Add the local Swift package and link its `TextFoldZotero` product. Present its SwiftUI view in a sheet or on a dedicated screen since it supplies its own navigation stack.

```swift
import TextFoldZotero

ZoteroBrowser { source in
    switch source {
    case let .file(url, fileName, reference):
        try await importDocument(at: url, named: fileName, zotero: reference)
    case let .link(url, reference):
        try await importLink(url, zotero: reference)
    }
}
```

The callback runs on the main actor. Delegate expensive parsing to a background task and await it before returning. Consume the file URL during the callback or copy it into app-owned storage there. Use the supplied filename to select the format since the downloaded URL is temporary. The browser holds Files access for the duration of the callback and the client deletes downloaded files when it returns or throws. Throw an error with a localized message to show why an import failed.

Persist the optional `ZoteroReference` with the document if your host supports provenance. It carries the library and item IDs, selected attachment key, source URL, title, and citekey when Zotero provides one. The host owns fetching link content and must apply its normal URL handling. Zotero credentials and signed storage download URLs are never passed to the callback.

Run `swift test --package-path ios/Zotero` from the repository root. The tests use synthetic inputs and a local scripted transport.
