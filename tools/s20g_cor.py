#!/usr/bin/env python3
"""Cor fixa (modo direto) nos 8 LEDs do XPG Spectrix S20G (controlador Realtek RTS5765DL).

Protocolo extraído do AacHal_x64.dll (ENE): comandos NVMe admin de fabricante
0xFA (ler) / 0xFB (escrever) que o firmware repassa ao chip ENE em I2C 0x67.
Uso: sudo python3 s20g_cor.py R G B [efeito] [velocidade] [direcao] [/dev/nvmeN]
  sem /dev/nvmeN, o S20G é localizado sozinho; qualquer outro SSD é recusado
  efeito: direto (padrao), static, breathing, strobing, cycle, rainbow, breath_rainbow,
          comet, rainbow_comet, moving_flash, flash_and_dash, wave, glowing_yoyo, starry_night
  velocidade: 0..2 (0 = mais rapido), direcao: 0 ou 1
"""
import ctypes, fcntl, os, re, struct, sys, time

NVME_IOCTL_ADMIN_CMD = 0xC0484E41  # _IOWR('N', 0x41, struct nvme_passthru_cmd) (72 bytes)
FMT = "<BBHIIIQQII6III"            # opcode flags rsvd nsid cdw2 cdw3 metadata addr mlen dlen cdw10-15 timeout result


def admin(fd, opcode, cdw10, cdw12, cdw13, buf):
    cbuf = ctypes.create_string_buffer(bytes(buf), len(buf))
    cmd = bytearray(struct.pack(FMT, opcode, 0, 0, 0, 0, 0, 0, ctypes.addressof(cbuf), 0, len(buf),
                                cdw10, 0, cdw12, cdw13, 0, 0, 1000, 0))
    status = fcntl.ioctl(fd, NVME_IOCTL_ADMIN_CMD, cmd)
    if status != 0:
        raise SystemExit(f"Comando 0x{opcode:02X} cdw12=0x{cdw12:08X} falhou: status NVMe 0x{status:X}")
    return cbuf.raw


def reg(r):  # CDW12 = registrador ENE com bytes trocados << 16 | endereço I2C 0xCE
    return (((r & 0xFF) << 8 | r >> 8) << 16) | 0xCE


def ler(p):
    try:
        with open(p) as f:
            return f.read().strip()
    except OSError:
        return ""


def eh_s20g(nome):  # mesma regra do app: modelo + controlador Realtek 10ec:5765
    base = f"/sys/class/nvme/{nome}"
    pci = f"{ler(base + '/device/vendor')}:{ler(base + '/device/device')}"
    return "SPECTRIX S20G" in ler(base + "/model").upper() and pci == "0x10ec:0x5765"


def achar_s20g():
    try:
        nomes = sorted(os.listdir("/sys/class/nvme"))
    except OSError:
        nomes = []
    return next((f"/dev/{n}" for n in nomes if re.fullmatch(r"nvme[0-9]+", n) and eh_s20g(n)), None)


EFEITOS = {"static": 1, "breathing": 2, "strobing": 3, "cycle": 4, "rainbow": 5,
           "breath_rainbow": 6, "comet": 7, "rainbow_comet": 8, "moving_flash": 9,
           "flash_and_dash": 10, "wave": 11, "glowing_yoyo": 12, "starry_night": 13}


def main():
    if len(sys.argv) < 4:
        raise SystemExit(__doc__)
    def num(txt, nome, lo, hi):
        try:
            v = int(txt, 0)
        except ValueError:
            raise SystemExit(f"{nome} deve ser um número inteiro (veio {txt!r}).")
        if not lo <= v <= hi:
            raise SystemExit(f"{nome} deve estar entre {lo} e {hi} (veio {v}).")
        return v

    r, g, b = (num(x, c, 0, 255) for x, c in zip(sys.argv[1:4], "RGB"))
    extra = [a for a in sys.argv[4:] if not a.startswith("/dev/")]
    devs = [a for a in sys.argv[4:] if a.startswith("/dev/")]
    if len(devs) > 1 or len(extra) > 3:
        raise SystemExit("Argumentos demais.\n" + __doc__)
    nome = extra[0].lower() if extra else "direto"
    if nome != "direto" and nome not in EFEITOS:
        raise SystemExit(f"Efeito desconhecido: {nome}\n" + __doc__)
    if nome == "direto" and len(extra) > 1:
        raise SystemExit("O modo direto não tem velocidade nem direção.")
    vel = num(extra[1], "Velocidade", 0, 2) if len(extra) > 1 else 0
    dirc = num(extra[2], "Direção", 0, 1) if len(extra) > 2 else 0
    # Só procura o SSD depois de validar todos os argumentos, para as mensagens saírem certas.
    dev = devs[0] if devs else achar_s20g()
    if dev is None:
        raise SystemExit("XPG Spectrix S20G não encontrado. Nada foi enviado.")
    if not re.fullmatch(r"/dev/nvme[0-9]+", dev):
        raise SystemExit(f"Dispositivo inválido: {dev}")
    if not eh_s20g(dev[len("/dev/"):]):
        raise SystemExit(f"{dev} não é um XPG Spectrix S20G (modelo/controlador). Nada foi enviado.")
    if nome == "direto":
        reg_cor, modo = 0x8100, bytes([1, 0, 0, 0])
    else:
        reg_cor, modo = 0x8160, bytes([0, EFEITOS[nome], vel & 0xFF, dirc & 1])
    fd = os.open(dev, os.O_RDONLY)
    try:
        for _ in range(5):  # como o software oficial: a leitura às vezes volta ff ff / 68 00
            ident = admin(fd, 0xFA, 1, reg(0xF01C), 0x82100002, b"\0" * 4)
            if ident[:2] == b"\x68\x02":
                break
            time.sleep(0.02)
        else:
            raise SystemExit(f"Chip ENE não respondeu 68 02 (veio {ident[:2].hex(' ')}). Nada foi escrito.")
        admin(fd, 0xFB, 6, reg(reg_cor), 0x03100018, bytes([r, b, g]) * 8)  # cores (ordem R,B,G); 0x8100 direto, 0x8160 efeito
        admin(fd, 0xFB, 1, reg(0x8020), 0x03100004, modo)   # 0x8020: direto, efeito, velocidade, direcao
        admin(fd, 0xFB, 1, reg(0x802F), 0x01100001, b"\x01\x00\x00\x00")   # aplicar
    finally:
        os.close(fd)
    print(f"OK: cor {r},{g},{b}, efeito {nome} enviado para {dev}")


if __name__ == "__main__":
    main()
