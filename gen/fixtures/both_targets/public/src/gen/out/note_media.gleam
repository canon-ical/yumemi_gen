//// GENERATED from src/service/note_media.gleam [sha256:7648cc68a33d] — do not edit

import yumemi/blob.{type Blob}

pub type NoteId =
  String

pub type Out {
  Out(id: NoteId, images: List(Blob))
}
