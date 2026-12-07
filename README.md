# S20G RGB

Controle completo do RGB do SSD **XPG Spectrix S20G** no Linux, sem o software oficial da XPG
(que só existe para Windows).

App desktop em **Flutter** com barra de título nativa do GNOME, mais um processo auxiliar em
**Dart** que fala com o SSD direto pelo kernel (`NVME_IOCTL_ADMIN_CMD`).

> ⚠️ Projeto não oficial. Sem relação com XPG/ADATA, ENE ou ASUS.
> Use por sua conta e risco — leia [Segurança](#segurança) antes.

## O que o app faz

**Cores**
- Cor fixa nos **8 LEDs** de uma vez ou **LED por LED** (modo "Individual"; Ctrl+clique soma ou tira LEDs da seleção).
- Editor de cor com **matiz, saturação e brilho**, **R, G e B** (0–255), campo **hex** (6 ou 3 dígitos;
  confirma com Enter ou ao clicar fora) e paleta rápida.

**Efeitos** — os 13 efeitos de hardware do chip, mais o modo direto:

| Nº | Efeito | Velocidade | Direção | Usa suas cores |
|---|---|:-:|:-:|:-:|
| 0 | Direto (cor fixa por LED) | | | ✓ |
| 1 | Static | | | ✓ |
| 2 | Breathing | ✓ | | ✓ |
| 3 | Strobing | ✓ | | ✓ |
| 4 | Color cycle | ✓ | | |
| 5 | Rainbow | ✓ | ✓ | |
| 6 | Breath rainbow | ✓ | | |
| 7 | Comet | ✓ | ✓ | ✓ |
| 8 | Rainbow comet | ✓ | ✓ | |
| 9 | Moving flash | ✓ | ✓ | ✓ |
| 10 | Flash and dash | ✓ | ✓ | |
| 11 | Wave | ✓ | | |
| 12 | Glowing yoyo | ✓ | | |
| 13 | Starry night | ✓ | | ✓ |

- **Velocidade** (rápida / média / lenta) e **direção** aparecem só nos efeitos que as suportam.
- **Prévia animada** dos 8 LEDs na tela (aproximação do efeito real).

**Uso**
- **Aplicar** manualmente ou ligar **"Aplicar enquanto edita"** (começa sempre desligado).
- **Desligar** os LEDs com um clique.
- **Lembra o último estado aplicado** (`~/.config/s20g_rgb/state.json`) e mostra ao abrir.
- **Restaurar ao ligar o PC**: instala um serviço do systemd (`s20g-rgb.service`) que reaplica no
  boot a **última cor aplicada com sucesso** (é preciso ter aplicado uma cor antes de ativar).
  Desligar a opção remove o serviço e os arquivos.
- Pede a senha **uma vez** (via `pkexec`) e mantém o acesso enquanto o app está aberto.
- Reconhece o SSD pelo modelo e pelo controlador (`XPG SPECTRIX S20G`, Realtek `10ec:5765`);
  outros SSDs são recusados.

## Instalar

Baixe o pacote na página de [Releases](https://github.com/LkSayajjym/s20g-rgb/releases).

**Ubuntu / Debian (`.deb`)**

```bash
sudo apt install ./s20g-rgb_1.1.0_amd64.deb
```

Depois é só procurar **S20G RGB** no menu de apps (ou rodar `s20g-rgb`).
Para remover: `sudo apt remove s20g-rgb` — também apaga o serviço de inicialização, se ativado.
Para apagar também a cor salva em `/etc/s20g-rgb.json`: `sudo apt purge s20g-rgb`.

**Outras distros (`.tar.gz`)**

```bash
tar -xzf s20g-rgb-1.1.0-linux-x64.tar.gz
cd s20g-rgb-1.1.0-linux-x64
sudo ./install.sh      # para remover: sudo ./uninstall.sh
```

Os dois instalam em `/opt/s20g-rgb`, com atalho no menu, ícone e uma regra do polkit para o
pedido de senha. Use um ou outro: o `install.sh` e o `uninstall.sh` recusam rodar se o app foi
instalado pelo `.deb`. Confira os arquivos com o `SHA256SUMS` da release.

## Requisitos

- Linux com GNOME (testado no Ubuntu 26.10, Wayland).
- XPG Spectrix S20G (controlador Realtek RTS5765DL). Testado com firmware `VC0S0311`.
- `pkexec` (polkit).
- Para compilar: Flutter 3.50+ com suporte a Linux desktop.

## Compilar e rodar

```bash
./build.sh
./build/linux/x64/release/bundle/s20g_rgb
```

O `build.sh` compila o app, compila o helper (`dart compile exe`) e coloca o `s20g_helper` ao lado
do executável.

Para testar sem o SSD (chip simulado):

```bash
S20G_FAKE=1 ./build/linux/x64/release/bundle/s20g_rgb
```

Testes: `flutter test` (protocolo com chip simulado, busca do SSD no sysfs, validação do estado e
o helper rodando em modo simulado com entradas inválidas).

Gerar os pacotes de release (saem em `dist/`):

```bash
packaging/package.sh
```

## Linha de comando

Script Python independente, sem dependências. Ele localiza o S20G sozinho (pelo modelo e pelo
controlador) e recusa qualquer outro SSD; todos os argumentos são validados antes de enviar algo.

```bash
sudo python3 tools/s20g_cor.py 0 0 255                # azul fixo
sudo python3 tools/s20g_cor.py 255 0 0 breathing 1    # efeito, velocidade
sudo python3 tools/s20g_cor.py 0 0 0 rainbow 0 1      # efeito, velocidade, direção
```

O helper também reaplica o estado salvo em `/etc/s20g-rgb.json` (é o que o serviço de boot usa).
Ele localiza o S20G sozinho pelo sysfs, sem depender de `/dev/nvme0`:

```bash
sudo ./build/helper/s20g_helper --boot
```

Para rodar o app pela pasta do projeto sem empacotar, use `S20G_DEV=1 flutter run -d linux`.

## Como funciona

Os LEDs são controlados por um chip **ENE** ligado ao controlador do SSD. O software oficial manda
**comandos NVMe de fabricante**, e o firmware do SSD os repassa ao chip por I²C:

- `0xFB` grava e `0xFA` lê registradores do chip ENE (endereço I²C `0x67`).
- Cores em `0x8100` (modo direto) ou `0x8160` (efeitos), na ordem **R, B, G**.
- Modo em `0x8020`: `[direto, efeito, velocidade, direção]`; aplicar em `0x802F`.

Detalhes completos em [docs/PROTOCOL.md](docs/PROTOCOL.md).

### Estrutura

| Caminho | O que é |
|---|---|
| `lib/main.dart` | Interface (Flutter) |
| `lib/src/protocol.dart` | Protocolo ENE/NVMe em Dart puro, via FFI |
| `lib/src/helper_client.dart` | Inicia o helper com `pkexec` e troca JSON com ele |
| `lib/src/state_store.dart` | Último estado aplicado |
| `bin/s20g_helper.dart` | Helper que roda como root; também instala o serviço de boot |
| `linux/runner/my_application.cc` | Janela GTK e barra de título nativa |
| `tools/s20g_cor.py` | Versão em linha de comando (Python) |
| `packaging/` | Ícone, atalho do menu, regra do polkit e scripts que geram o `.deb` e o `.tar.gz` |
| `test/` | Testes do protocolo, da busca do SSD e do helper (chip simulado) |

## Segurança

- Os comandos vão **só para o chip de LED**; a área de dados do SSD não é lida nem gravada.
- **Não faça leituras longas dos registradores do chip.** Leituras de 24 bytes de `0x8100`/`0x8160`
  devolveram lixo do controlador e deixaram o chip sem responder até reiniciar o PC. Por isso o app
  **não lê o estado do chip**; ele só faz a detecção curta (`0xF01C`, 2 bytes), como o software oficial.
- Se o app disser que aplicou e os LEDs não mudarem, **reinicie o PC**.
- A leitura de detecção é instável nesse SSD (às vezes volta `ff ff` ou `68 00`); o app tenta 5 vezes e,
  se falhar, só mostra um aviso.

## Limitações

- A cor do modo direto provavelmente **não fica salva no SSD** ao desligar — use "Restaurar ao ligar o PC".
- O app não sabe se a cor foi mudada por outro programa; mostra o último estado que ele mesmo aplicou.
- Velocidades `0xFE`/`0xFF` aceitas pela DLL oficial não foram investigadas.
- Só testado no S20G. Outros SSDs XPG com RGB podem usar outro controlador e outro caminho.

## Licença

[MIT](LICENSE).
