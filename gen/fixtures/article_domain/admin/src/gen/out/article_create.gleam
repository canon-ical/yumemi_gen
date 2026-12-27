//// GENERATED from src/article/create.gleam [sha256:cb90b5f8300c] — do not edit

pub type Slug =
  String

pub type Phase {
  Draft
  Scheduled
  Published
  Retracted
}

pub type Out {
  Out(slug: Slug, phase: Phase)
}
