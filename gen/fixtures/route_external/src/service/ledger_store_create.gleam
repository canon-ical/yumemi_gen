import gen/face.{type Face, Test}
import gen/root/ledger_store_create.{type Root, type Service, Service}
import yumemi/effect.{type Effect, Write}

pub const effect: Effect = Write

pub const faces: List(Face) = [Test]

pub type Args {
  Args
}

pub type Error

pub const service: Service(Args, Nil, Error) = Service(allow: [], logic: logic)
