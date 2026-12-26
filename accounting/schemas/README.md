# Schemas

| File | What it describes | SHA-256 |
|---|---|---|
| `J1201016.xsd` | a tax invoice | `a0154f78946ca964a3fba6849dda114986d037cbf8540fc997273d19089e2c59` |
| `common_types.xsd` | the types that it uses | `f53226747bda74c793f2fd9e9b55d55e5073219f866b2cd29c10e60ba340fef1` |
| `check01.xsd` | a receipt | `e4764f79a936d9e581acf8f9fddbe6dfcebf1d7117d145c6b482b27cc9481337` |
| `zrep01.xsd` | a Z report | `420b1e56606ac380f3cf674201a27d9c65c2093ae856e3d8059727181bbc1cba` |
| `exchange.xsd` | the messages between Navision and BAS | |

The first four are by the State Tax Service of Ukraine and unchanged. What it publishes on its site is under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) unless it says otherwise. It has the forms in its
[register](https://tax.gov.ua/data/material/000/006/58768/Forms_deklar.htm), and the receipts in the
[description of the server](https://tax.gov.ua/baneryi/programni-rro/opis-ari-fiskalnogo-servera/opis-ari--kontrolyuyuchogo-organu/)
that takes them.

These copies come from [l10n_ua](https://github.com/NadozirnySvyatoslav/l10n_ua) and
[SimplyAddinConnect](https://github.com/VSydorenko/SimplyAddinConnect), because the tax service's site does not let
programs in. Compare them with the originals before you rely on them.

`exchange.xsd` was written for this repository.
