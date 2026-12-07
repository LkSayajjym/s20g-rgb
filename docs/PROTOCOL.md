# Protocolo RGB do XPG Spectrix S20G

Descoberto por engenharia reversa do pacote que acompanha o *XPG RGB Software* v1.00.04 (2022-04-22).
Nenhum arquivo proprietário está neste repositório; aqui só está o que foi aprendido.

## Componentes do software oficial

| Arquivo | Autor | Papel |
|---|---|---|
| `Gaming.exe` | XPG | Interface |
| `AacSetup_M2.exe` | ENE / ASUS (Aura) | Instalador WiX do componente de RGB para M.2 |
| `AacHal_x64.dll` | ENE Technology | Encontra o SSD e envia os comandos (a parte que importa) |
| `MKlibrary_Beagle_x64.dll` | Maxio | Caminho para controladores Maxio; **não usado** pelo S20G |

A `AacHal` tem uma classe por controlador: `EHDCtrl_SMI_NVMe` (Silicon Motion, opcode `0xC2`),
`EHDCtrl_Inbox_NVMe` e `EHDCtrlRealTekInboxNVMe`. O S20G usa a da **Realtek**.

## Hardware

- SSD: XPG Spectrix S20G, firmware `VC0S0311`.
- Controlador: **Realtek RTS5765DL** (PCI `10ec:5765`).
- Chip de LED: **ENE**, no I²C interno do SSD, endereço `0x67` (`0xCE` em 8 bits). 8 LEDs.

## Transporte

Comandos **NVMe admin de fabricante**. No Windows a DLL usa `IOCTL_STORAGE_PROTOCOL_COMMAND`
(`0x2DD3C0`); no Linux o equivalente é `NVME_IOCTL_ADMIN_CMD` (`0xC0484E41`).

| Campo | Valor |
|---|---|
| opcode | `0xFB` escrever, `0xFA` ler |
| CDW10 | tamanho dos dados em dwords (`ceil(bytes / 4)`) |
| CDW12 | `(registrador com os bytes trocados) << 16 \| 0xCE` |
| CDW13 | escrita: `0x031000NN` (bloco) ou `0x011000NN` (1 byte); leitura: `0x821000NN` — `NN` = bytes |
| dados | `data_len` = bytes arredondados para múltiplo de 4 |

Exemplo — CDW12 do registrador `0x8020`: bytes trocados → `0x2080` → `0x208000CE`.

## Registradores ENE

| Registrador | Tamanho | Uso |
|---|---|---|
| `0xF01C` | 2 | Identificação; espera-se `68 02` |
| `0x8100` | 24 | Cores do modo direto, 8 × (R, **B**, G) |
| `0x8160` | 24 | Cores dos efeitos, 8 × (R, **B**, G) |
| `0x8020` | 4 | `[direto, efeito, velocidade, direção]` |
| `0x802F` | 1 | Aplicar (`01`) |
| `0x80F2` | 1 | Fase da animação, para sincronizar efeitos entre dispositivos (não é "salvar") |

### Sequências

**Cor fixa (modo direto)**
1. `0xFB` → `0x8100`, 24 bytes de cor
2. `0xFB` → `0x8020`, `01 00 00 00`
3. `0xFB` → `0x802F`, `01`

**Efeito**
1. `0xFB` → `0x8160`, 24 bytes de cor
2. `0xFB` → `0x8020`, `00 EE VV DD` (efeito, velocidade, direção)
3. `0xFB` → `0x802F`, `01`

**Detecção**: `0xFA` em `0xF01C`, 2 bytes, CDW10 = 1, CDW13 = `0x82100002`; até 5 tentativas.

### Efeitos

Os números vêm da tabela de efeitos da `AacHal` e coincidem com os modos ENE do OpenRGB.

| Nº | Nome na DLL | Equivalente OpenRGB |
|---|---|---|
| 1 | Static | Static |
| 2 | Breathing | Breathing |
| 3 | Strobing | Flashing |
| 4 | Color cycle | Spectrum Cycle |
| 5 | Rainbow | Rainbow |
| 6 | Breath_rainbow | Spectrum Cycle Breathing |
| 7 | Comet | Chase Fade |
| 8 | Rainbow_Comet | Spectrum Cycle Chase Fade |
| 9 | Moving_Flash | Chase |
| 10 | Flash_and_Dash | Spectrum Cycle Chase |
| 11 | Wave | Spectrum Cycle Wave |
| 12 | Glowing_Yoyo | Chase Rainbow Pulse |
| 13 | Starry_Night | Random Flicker |

Velocidade: `0` (rápida) a `2` (lenta); a DLL também aceita `0xFE`/`0xFF` (efeito desconhecido).
Direção: `0` ou `1`.

## Cuidados observados no hardware real

- A leitura de `0xF01C` é instável: já voltou `68 02`, `ff ff`, `68 00` e `00 00`.
- Leituras de **24 bytes** de `0x8100`/`0x8160` devolveram texto do controlador (número de série) e, em
  seguida, o chip parou de responder: escritas eram aceitas (status 0) sem efeito nos LEDs. **Reiniciar o
  PC** resolveu. Leituras do modo (`0x8020`) também não refletiam o estado real.
- Conclusão: **não ler o estado do chip**. O software oficial também não lê; só faz a detecção.
