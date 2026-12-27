// ★ 順序列が Option ── 生成器が名指しで止まる(exit 4)。
import entity/album.{type Album}
import gen/types/photo_id.{type PhotoId}
import gen/types/photo_order.{type PhotoOrder}
import gleam/option.{type Option}
import yumemi/er.{type Held}
import yumemi/verbs

pub type Photo {
  Photo(id: PhotoId, album: Held(Album), order: Option(PhotoOrder))
}

pub fn key(it: Photo) -> PhotoId {
  it.id
}

pub const collection: String = "photos"

pub fn ordered_by() -> verbs.Order {
  verbs.order("order") |> verbs.within(["album"])
}
