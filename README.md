# MiQat

App macOS per messaggi peer-to-peer cifrati end-to-end, senza server in mezzo.
Ogni Mac è sia client sia server; il primo contatto avviene con un codice invito.

Architettura: [documento di progetto](https://claude.ai/artifact/DbG6dP4rUaf6joNwA8knmj).

## Struttura

| Percorso | Contenuto |
| --- | --- |
| `App/` | App SwiftUI (finestra a due colonne + barra dei menu) |
| `Packages/MiQatKit/` | Pacchetto SwiftPM con la logica |
| `MiQatCore` | Modelli: contatti, messaggi, endpoint, orologio Lamport |
| `MiQatCrypto` | Identità da chiave di recupero, chiavi di dispositivo, fingerprint (Noise e HPKE in arrivo) |
| `MiQatNet` | Listener, Bonjour, port mapping PCP/NAT-PMP/UPnP |
| `MiQatStore` | Persistenza (in memoria ora, GRDB in M3) |
| `MiQatEngine` | Consegna, retry, sync, gossip degli indirizzi |

## Sviluppo

Requisiti: macOS 15+, Xcode 16+, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen            # genera MiQat.xcodeproj da project.yml
open MiQat.xcodeproj

cd Packages/MiQatKit && swift test
```

Il progetto Xcode non è versionato: si rigenera da `project.yml`.

## Stato

Milestone M0 (fondamenta). Nessuna funzione di rete o cifratura è ancora pronta all'uso.
