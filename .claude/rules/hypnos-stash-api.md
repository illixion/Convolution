---
paths:
  - "Hypnos/Hypnos/Services/StashAPIClient.swift"
  - "Hypnos/Hypnos/Services/GraphQL*Source.swift"
  - "Hypnos/Hypnos/Model/MediaMetadata.swift"
  - "Hypnos/Hypnos/Views/MediaDetailSheet.swift"
  - "Hypnos/Hypnos/Views/Pictures/GalleryGridView.swift"
  - "Hypnos/Hypnos/Views/Videos/VideoGalleryView.swift"
---

# Hypnos: Stash API client, detail sheet and multi-select

Moved out of `CLAUDE.md`.

### API Client
`StashAPIClient` is an actor that handles GraphQL communication with Stash server. Accessible via `appModel.apiClient` (private(set)). Supports:
- **List queries:** `findImages`, `findScenes`, `findGalleries`, `findTags`, `findStudios`, `findPerformers` (paginated, with filters)
- **Detail queries:** `fetchImageDetail(id:)` → `ImageDetail`, `fetchSceneDetail(id:)` → `SceneDetail` (on-demand full metadata)
- **Mutations:** `updateImage`/`updateScene` (full field update), `updateImageRating`/`updateSceneRating`, the image and scene activity-counter increment/decrement mutations
- **Delete:** `destroyImage`/`destroyScene` (single), `destroyImages`/`destroyScenes` (bulk), with `deleteFile` and `deleteGenerated` options
- Server config persisted via UserDefaults

### Media Metadata & Detail Views
- **MediaMetadata.swift** - Lightweight shared structs: `MediaTag`, `MediaPerformer`, `MediaStudio`, `MediaGalleryRef`, `MediaGroupRef`, plus full detail structs `ImageDetail` and `SceneDetail` (fetched on-demand, not in list queries)
- **MediaDetailSheet** - Two-tab sheet (Info read-only + Edit) opened from the ornament Info button. Info tab shows file metadata, associations (tags/performers/studio/galleries as chips via `FlowLayout`), and stats. Edit tab has searchable pickers for tags/performers/studio, text fields, rating editor, URL list, and organized toggle. **Edits are committed automatically when the sheet closes** (both the "Done" button and swipe/other dismissal via `onDisappear`) — there is no explicit Save button; `commitChanges(using:)` writes only when `hasUnsavedChanges` (diffed against an `EditSnapshot` baseline). activity counter +/- is committed immediately (separate from the save-on-close path). On a successful save the `onSaved(rating100)` callback lets the presenting ornament update `windowModel.image`/`video.rating100` so the Info icon refreshes live. Delete section at bottom with confirmation dialog ("Remove from Stash" vs "Delete File from Disk")

### Multi-Select
Gallery grids (`GalleryGridView`, `VideoGalleryView`) support multi-select mode:
- Toolbar "Select" button toggles `appModel.isSelectingImages`/`isSelectingVideos`
- Thumbnails show checkbox overlay; tapping toggles selection in `selectedImageIds`/`selectedVideoIds` (Set<String> of stash IDs)
- Bottom selection toolbar: Select All / Deselect All, count label, Delete button with bulk confirmation dialog
- Bulk delete via `destroyImages`/`destroyScenes` API calls
