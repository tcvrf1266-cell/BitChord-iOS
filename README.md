# BitChord iOS (fork personale)

Fork personale di [maanya145/BitChord-iOS](https://github.com/maanya145/BitChord-iOS), usato per prove e modifiche private. Non è un progetto pubblico: non ci sono release ufficiali, supporto o istruzioni di installazione.

## Com'è organizzato

Il ramo `main` è l'app com'è adesso, su tutti i dispositivi. Il lavoro si fa sui rami `claude/*` ed entra in `main` con una pull request.

| Cartella | Che cosa contiene |
| --- | --- |
| `App/`, `BitChordKit/` | L'app per iPhone e iPad, che è anche quella per Mac |
| `mac/` | Ciò che serve per compilarla e pubblicarla sul Mac |
| `tv/` | L'app per Google TV, Android TV e Fire TV: le nostre modifiche a BitChord for Android |
| `pc/` | L'app per Windows: le nostre modifiche a BitChord-PC |
| `scripts/` | Compilazione, prove e controlli |

Le versioni si pubblicano solo da `main`. L'IPA si avvia a mano con *Build IPA*. TV, PC e Mac escono da soli quando in `main` arriva un numero di versione nuovo; senza un numero nuovo non esce niente. Ogni versione pubblicata lascia un'etichetta sul suo codice: `ios-2.0.215`, `tv-v2.0.21`, `pc-v2.0.27`, `mac-v2.0.6`.

## Modifiche

Questo fork contiene modifiche di tcvrf1266-cell a partire da dicembre 2026, rispetto a BitChord for iOS 1.0.2 di maanya145. La cronologia dei commit di ogni ramo indica cosa è stato cambiato e quando.

## Crediti

- **BitChord for iOS** di [maanya145](https://github.com/maanya145/BitChord-iOS), il port iOS da cui parte questo fork.
- **BitChord for Android** di [Kushagra Singh](https://github.com/kushagrasinghx/BitChord) (GPL-3.0): design, funzioni e comportamento dell'app vengono da quel progetto.
- [binimum](https://github.com/binimum/am-lyrics) per l'animazione dei testi in stile Apple.
- **Orchard** di [SFG545](https://github.com/SFG5453/Orchard): l'analizzatore Automix e diversi file Automix vengono da Orchard e restano sotto AGPL-3.0.
- Codice, modelli e librerie di terze parti (AMSMB2, libsmb2, ONNX Runtime, Beat This!, Open-Unmix, NewPipe Extractor, InnerTubeX, zemer-cipher, Kizzy, AndroidX Palette e altri) sono elencati con la loro licenza in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

## Note legali

BitChord è un client audio indipendente. Non è affiliato, approvato o collegato a Google LLC, YouTube, YouTube Music o Apple Inc. Non ospita né distribuisce musica protetta da copyright. Ognuno è responsabile di usarlo nel rispetto delle leggi sul diritto d'autore del proprio paese e dei Termini di servizio di YouTube.

## Licenza

Distribuito sotto la [GNU General Public License v3.0](LICENSE), come BitChord for Android e BitChord for iOS. I file che vengono da Orchard restano sotto la [GNU Affero General Public License v3.0](LICENSES/AGPL-3.0.txt), come indicato nelle loro intestazioni. Chi riceve una copia dell'app ha diritto al codice sorgente corrispondente, che è in questo repository. L'elenco completo delle opere di terze parti è in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
