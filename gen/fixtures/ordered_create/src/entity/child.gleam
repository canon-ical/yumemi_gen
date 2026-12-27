import entity/parent.{type Parent}
import gen/types/child_id.{type ChildId}
import gen/types/child_name.{type ChildName}
import gen/types/child_order.{type ChildOrder}
import yumemi/er.{type Held}
import yumemi/verbs

pub type Child {
  Child(id: ChildId, parent: Held(Parent), name: ChildName, order: ChildOrder)
}

pub fn key(it: Child) -> ChildId {
  it.id
}

pub const collection: String = "children"

pub fn ordered_by() -> verbs.Order {
  verbs.order("order") |> verbs.within(["parent"])
}
