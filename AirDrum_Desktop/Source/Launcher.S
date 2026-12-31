.intel_syntax noprefix
.text
.global start
start:
    cld
    sub rsp, 104
    xor ecx, ecx
    lea rdx, module_path[rip]
    mov r8d, 32768
    call QWORD PTR fn_getmodule[rip]
    test eax, eax
    jz failure
    cmp eax, 32768
    jae failure
    lea rdx, module_path[rip]
    lea rcx, [rdx + rax * 2]
find_slash:
    cmp rcx, rdx
    je failure
    sub rcx, 2
    cmp WORD PTR [rcx], 92
    jne find_slash
    lea r12, [rcx + 2]
    mov rdi, r12
    lea rsi, script_name[rip]
copy_script:
    lodsw
    stosw
    test ax, ax
    jne copy_script
    lea rcx, module_path[rip]
    call QWORD PTR fn_getattributes[rip]
    mov WORD PTR [r12], 0
    cmp eax, -1
    je failure

    lea rcx, system_path[rip]
    mov edx, 32700
    call QWORD PTR fn_getsystem[rip]
    test eax, eax
    jz failure
    cmp eax, 32700
    jae failure
    lea rdx, system_path[rip]
    lea rdi, [rdx + rax * 2]
    lea rsi, powershell_suffix[rip]
copy_suffix:
    lodsw
    stosw
    test ax, ax
    jne copy_suffix

    lea rcx, system_path[rip]
    lea rdx, command_line[rip]
    xor r8d, r8d
    xor r9d, r9d
    mov QWORD PTR [rsp + 32], 0
    mov QWORD PTR [rsp + 40], 0x08000000
    mov QWORD PTR [rsp + 48], 0
    lea rax, module_path[rip]
    mov [rsp + 56], rax
    lea rax, startup[rip]
    mov [rsp + 64], rax
    lea rax, process[rip]
    mov [rsp + 72], rax
    call QWORD PTR fn_create[rip]
    test eax, eax
    jz failure
    xor ecx, ecx
    call QWORD PTR fn_exit[rip]
failure:
    xor ecx, ecx
    lea rdx, error_msg[rip]
    lea r8, title[rip]
    mov r9d, 16
    call QWORD PTR fn_message[rip]
    mov ecx, 1
    call QWORD PTR fn_exit[rip]

# The build script maps the following page as writable, non-executable data.
.org 0x1000
.p2align 3
.global import_directory, kernel_lookup, user_lookup, kernel_iat, user_iat
.global kernel_name, user_name, names_getmodule, names_getsystem, names_create, names_exit, names_message, names_getattributes
import_directory: .zero 60
.p2align 3
kernel_lookup: .zero 48
user_lookup: .zero 16
kernel_iat:
fn_getmodule: .quad 0
fn_getsystem: .quad 0
fn_getattributes: .quad 0
fn_create: .quad 0
fn_exit: .quad 0
.quad 0
user_iat:
fn_message: .quad 0
.quad 0

kernel_name: .asciz "KERNEL32.dll"
user_name: .asciz "USER32.dll"
.p2align 1
names_getmodule: .short 0; .asciz "GetModuleFileNameW"
.p2align 1
names_getsystem: .short 0; .asciz "GetSystemDirectoryW"
.p2align 1
names_getattributes: .short 0; .asciz "GetFileAttributesW"
.p2align 1
names_create: .short 0; .asciz "CreateProcessW"
.p2align 1
names_exit: .short 0; .asciz "ExitProcess"
.p2align 1
names_message: .short 0; .asciz "MessageBoxW"
.p2align 1
script_name: .string16 "AirDrum.ps1"
powershell_suffix: .string16 "\\WindowsPowerShell\\v1.0\\powershell.exe"
command_line: .string16 "powershell.exe -NoLogo -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File .\\AirDrum.ps1"
error_msg: .string16 "Could not start Windows PowerShell. Extract the entire AirDrum folder and try again."
title: .string16 "AirDrum S3"
.p2align 3
startup: .long 104; .zero 100
process: .zero 24
module_path: .zero 65536
system_path: .zero 65536
