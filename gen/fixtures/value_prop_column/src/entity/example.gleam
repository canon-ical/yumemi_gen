import gen/types/title.{type Title}
import ledger_store.{type LedgerStoreId}
import yumemi/party.{type PartyId}

pub type Example {
  Example(ledger_store: LedgerStoreId, party: PartyId, title: Title)
}
