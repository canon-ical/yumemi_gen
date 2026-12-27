import gen/face.{type Face, Test}
import gen/root/author_profile_list.{type Root, type Service, Service}
import yumemi/effect.{type Effect, Read}

pub const effect: Effect = Read

pub const faces: List(Face) = [Test]

pub type Args {
  Args
}

pub type Error

pub const service: Service(Args, Nil, Error) = Service(allow: [], logic: logic)
