//// GENERATED from src/service/article_create.gleam [sha256:6f97ef7d58a5] — do not edit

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
