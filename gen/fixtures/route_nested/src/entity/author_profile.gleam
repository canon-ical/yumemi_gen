pub type AuthorProfile {
  AuthorProfile(id: String)
}

pub fn key(it: AuthorProfile) -> String {
  it.id
}

pub const collection: String = "author_profiles"
