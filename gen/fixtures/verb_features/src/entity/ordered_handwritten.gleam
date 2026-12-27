import entity/owner.{type Owner}
import gen/types/ordered_handwritten_id.{type OrderedHandwrittenId}
import gen/types/position.{type Position}
import yumemi/er.{type Held}
import yumemi/verbs

pub type OrderedHandwritten {
  OrderedHandwritten(
    id: OrderedHandwrittenId,
    owner: Held(Owner),
    position: Position,
  )
}

pub fn key(it: OrderedHandwritten) -> OrderedHandwrittenId {
  it.id
}

pub const collection: String = "ordered_handwrittens"

pub const handwritten_verbs: List(String) = ["create_ordered_handwritten"]

pub fn ordered_by() -> verbs.Order {
  verbs.order("position") |> verbs.within(["owner"])
}
