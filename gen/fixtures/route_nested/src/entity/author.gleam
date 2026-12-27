pub type Author {
  Author(id: String)
}

pub fn key(it: Author) -> String {
  it.id
}

pub const collection: String = "authors"
