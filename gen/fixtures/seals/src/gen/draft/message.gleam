//// GENERATED from entity.message [sha256:2c165a599c96] — do not edit

import entity/chat as entity_chat
import gen/types/message_id.{type MessageId}
import yumemi/er.{type Key}
import yumemi/sealed.{type OwnerKey, type Sealed}

pub type MessageDraft {
  MessageDraft(
    id: MessageId,
    chat: Key(entity_chat.Chat),
    body: Sealed(String, OwnerKey),
  )
}

pub type MessageCreated {
  MessageCreated(
    id: MessageId,
    chat: Key(entity_chat.Chat),
    body: Sealed(String, OwnerKey),
  )
}
