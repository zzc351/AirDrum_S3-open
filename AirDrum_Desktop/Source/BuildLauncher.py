"""Build the Windows x64 GUI launcher with GNU assembler and Python 3 on Linux."""
from pathlib import Path
import struct
import subprocess
import tempfile

source = Path(__file__).resolve().parent
with tempfile.TemporaryDirectory() as temp:
    obj = Path(temp) / "launcher.o"
    binary = Path(temp) / "launcher.bin"
    subprocess.run(["as", "--64", "-o", obj, source / "Launcher.S"], check=True)
    subprocess.run(["objcopy", "-O", "binary", "-j", ".text", obj, binary], check=True)
    symbols = {}
    for line in subprocess.check_output(["nm", "-g", obj], text=True).splitlines():
        offset, _, name = line.split()
        symbols[name] = int(offset, 16)
    body = bytearray(binary.read_bytes())

section_rva = 0x1000
section_split = 0x1000
header_size = 0x200
align = lambda value, multiple: (value + multiple - 1) // multiple * multiple
rva = lambda name: section_rva + symbols[name]

for index, (dll, imports) in enumerate((
    ("kernel", ("getmodule", "getsystem", "getattributes", "create", "exit")),
    ("user", ("message",)),
)):
    struct.pack_into("<IIIII", body, symbols["import_directory"] + index * 20,
                     rva(dll + "_lookup"), 0, 0, rva(dll + "_name"), rva(dll + "_iat"))
    for slot, name in enumerate(imports):
        for table in ("_lookup", "_iat"):
            struct.pack_into("<Q", body, symbols[dll + table] + slot * 8, rva("names_" + name))

headers = bytearray(header_size)
headers[:2] = b"MZ"
struct.pack_into("<I", headers, 0x3C, 0x80)
headers[0x80:0x84] = b"PE\0\0"
struct.pack_into("<HHIIIHH", headers, 0x84, 0x8664, 2, 0, 0, 0, 240, 0x22)
opt = 0x98
code = body[:section_split]
data = body[section_split:]
raw_size = align(len(data), 0x200)
struct.pack_into("<HBBIIIIIQII", headers, opt, 0x20B, 1, 0, len(code), raw_size, 0,
                 rva("start"), section_rva, 0x140000000, 0x1000, 0x200)
struct.pack_into("<HHHHHHIIIIHHQQQQII", headers, opt + 40,
                 6, 0, 1, 0, 6, 0, 0, align(section_rva + len(body), 0x1000), header_size,
                 0, 2, 0x8100, 0x100000, 0x1000, 0x100000, 0x1000, 0, 16)
struct.pack_into("<II", headers, opt + 112 + 8, rva("import_directory"), 60)
struct.pack_into("<II", headers, opt + 112 + 12 * 8, rva("kernel_iat"), 64)
struct.pack_into("<8sIIIIIIHHI", headers, opt + 240, b".text", len(code), section_rva, len(code),
                 header_size, 0, 0, 0, 0, 0x60000020)
struct.pack_into("<8sIIIIIIHHI", headers, opt + 280, b".data", len(data), section_rva + section_split, raw_size,
                 header_size + len(code), 0, 0, 0, 0, 0xC0000040)
(source.parent / "AirDrum.exe").write_bytes(headers + code + data.ljust(raw_size, b"\0"))
