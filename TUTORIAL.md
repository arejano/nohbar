# nohbar — Construindo uma Status Bar Wayland em Zig

Um guia completo, do zero, para criar uma barra de status simples e performática
para compositores Wayland baseados em wlroots (Sway, Hyprland, River, etc).

---

## Sumário

1. [Visão Geral: O Que Estamos Construindo](#1-visão-geral-o-que-estamos-construindo)
2. [Fundamentos: Como o Wayland Funciona](#2-fundamentos-como-o-wayland-funciona)
3. [O Protocolo Layer Shell](#3-o-protocolo-layer-shell)
4. [Conectando ao Wayland com Zig](#4-conectando-ao-wayland-com-zig)
5. [Criando a Superfície da Barra](#5-criando-a-superfície-da-barra)
6. [Renderização com wl_shm e Pixman](#6-renderização-com-wl_shm-e-pixman)
7. [Renderização de Texto com fcft](#7-renderização-de-texto-com-fcft)
8. [Comunicação com o Sway via IPC](#8-comunicação-com-o-sway-via-ipc)
9. [Loop Principal e Eventos](#9-loop-principal-e-eventos)
10. [Montando Tudo Junto: A Barra Completa](#10-montando-tudo-junto-a-barra-completa)
11. [Referências e Recursos](#11-referências-e-recursos)

---

## 1. Visão Geral: O Que Estamos Construindo

### 1.1 O que é uma status bar?

Uma **status bar** (barra de status) é um componente visual que fica fixo na tela
(typically no topo ou embaixo) e exibe informações como:

- Workspaces (espaços de trabalho)
- Relógio (hora e data)
- Nome da janela focada
- Volume, rede, bateria (futuro)

O Waybar é o exemplo mais popular. Nós vamos construir algo **muito mais simples**,
mas com a mesma arquitetura fundamental.

### 1.2 Por que Zig?

Zig é uma linguagem de systems programming que:
- Não tem garbage collector (performance consistente)
- Tem interop perfeita com C (podemos usar qualquer lib C)
- Tem um build system excelente
- É ideal para código que roda "bare metal" contra protocols de baixo nível

### 1.3 O que nossa barra vai ter (v1)

Para a primeira versão, apenas:
- **Workspaces** — indicador de quais workspaces existem e qual está ativo
- **Relógio** — hora e data atualizada a cada segundo

Nada de volume, rede, bateria. Simples e performático.

---

## 2. Fundamentos: Como o Wayland Funciona

### 2.1 A arquitetura client-server

Wayland é um protocolo **client-server**. Isso significa:

```
┌─────────────────────────────────────────────┐
│              COMPOSITOR (Server)             │
│  (Sway, Hyprland, River, etc)               │
│                                             │
│  - Gerencia as janelas                      │
│  - Desenha tudo na tela (compositing)       │
│  - Processa input (teclado, mouse)          │
│  - Fornece protocols para clients           │
└──────────────────┬──────────────────────────┘
                   │
            ┌──────┴──────┐
            │ Wayland     │
            │ Socket      │
            └──────┬──────┘
                   │
    ┌──────────────┼──────────────┐
    │              │              │
┌───┴───┐    ┌────┴────┐   ┌────┴────┐
│ Firefox│    │ Terminal │   │ nohbar  │  ← NOSSO PROGRAMA
│        │    │          │   │ (bar)   │
└────────┘    └──────────┘   └─────────┘
   client        client         client
```

**Ponto chave:** Nossa barra é apenas um **client Wayland**. Ela se conecta ao
compositor (Sway) da mesma forma que um Firefox ou um terminal se conecta.

### 2.2 Objetos e Registros

No Wayland, tudo é um **objeto**. O compositor expõe **globals** (objetos
disponíveis para todos os clients). Para descobrir quais globals existem,
o client usa o **wl_registry**.

Os globals que nos interessam:

| Global                    | O que faz                                          |
|---------------------------|----------------------------------------------------|
| `wl_compositor`           | Cria superfícies (areas retangulares na tela)      |
| `wl_shm`                  | Renderização via shared memory (CPU)               |
| `wl_output`               | Informações sobre monitores                        |
| `wl_seat`                 | Input (teclado, mouse)                             |
| `zwlr_layer_shell_v1`     | Cria superfícies "shell" (barras, overlays)        |

### 2.3 O ciclo de vida de um client Wayland

```
1. wl_display_connect()          → Conectar ao compositor
2. wl_display_get_registry()     → Descobrir globals disponíveis
3. wl_registry_bind()            → Obter referências aos globals
4. wl_display_roundtrip()        → Sincronizar estado
5. Criar superfícies e configurar
6. Loop de dispatch              → Processar eventos
7. wl_display_disconnect()       → Desconectar
```

### 2.4 Por que não GTK nem Qt?

O Waybar usa GTK. Nós **não vamos usar** nenhuma toolkit. Motivos:

1. **Performance** — GTK tem overhead de um framework completo
2. **Tamanho** — Nosso binário vai ser minúsculo comparado ao Waybar
3. **Controle total** — Sabemos exatamente o que acontece em cada frame
4. **Aprendizado** — Entendemos como Wayland funciona de verdade

A abordagem "raw" é: criar uma superfície via Wayland, alocar um buffer
em shared memory, desenhar pixels com Pixman, e enviar pro compositor.

---

## 3. O Protocolo Layer Shell

### 3.1 O problema

No Wayland normal, um client cria uma **janela** (via XDG Shell). Mas uma barra
de status **não é uma janela comum** — ela precisa:

- Ficar **sempre visível** (não pode ser minimizada)
- Ficar **acima ou abaixo** das outras janelas
- **Reservar espaço** na tela (as janelas maximizadas não devem cobri-la)
- Estar em uma **camada específica** (background, bottom, top, overlay)

O **wlr-layer-shell** é um protocolo wlroots que resolve exatamente isso.

### 3.2 As camadas (Layers)

O layer-shell define 4 camadas de empilhamento:

```
┌─────────────────────────────┐
│          OVERLAY            │  ← Lock screens, OSDs
├─────────────────────────────┤
│            TOP              │  ← NOSSA BARRA vai aqui
├─────────────────────────────┤
│          JANELAS            │  ← Apps normais (XDG Shell)
├─────────────────────────────┤
│           BOTTOM            │  ← Desktop icons
├─────────────────────────────┤
│         BACKGROUND          │  ← Wallpaper
└─────────────────────────────┘
```

Nossa barra vai na camada **TOP** — acima das janelas normais.

### 3.3 Âncoras (Anchors)

Âncoras definem onde a superfície fica "grudada" na tela:

```
    ┌──── top ────┐
    │              │
  left            right
    │              │
    └── bottom ──┘
```

Para uma barra no topo: anchor = `top | left | right` (ocupa toda a largura, grudada no topo).

### 3.4 Exclusive Zone

A **exclusive zone** é o número de pixels que a barra "reserva" na tela.
Se a barra tem 30px de altura e exclusive_zone = 30, as janelas maximizadas
vão começar 30px abaixo do topo.

```
┌──────────────────────────────┐ ← topo da tela
│  BAR (exclusive_zone = 30)   │ ← 30px reservados
├──────────────────────────────┤ ← janela começa aqui
│                              │
│        JANELA                │
│                              │
└──────────────────────────────┘
```

### 3.5 O fluxo do protocolo

```
1. Criar wl_surface
2. Obter zwlr_layer_surface via get_layer_surface()
3. Configurar: set_size(), set_anchor(), set_exclusive_zone()
4. commit() → compositor responde com configure event
5. ack_configure() → confirmar tamanho
6. Criar buffer, renderizar, attach buffer, commit
7. Barra aparece na tela!
```

---

## 4. Conectando ao Wayland com Zig

### 4.1 Dependências do sistema

No Arch Linux:

```bash
# Runtime
sudo pacman -S wayland wayland-protocols wlr-protocols fcft pixman fontconfig freetype2

# Build
sudo pacman -S zig pkg-config
```

No Fedora:

```bash
sudo dnf install wayland wayland-protocols wlr-protocols fcft-devel pixman-devel \
    fontconfig-devel freetype2-devel zig pkg-config
```

### 4.2 Configurando o build.zig

Para usar o zig-wayland, precisamos configurar o scanner de protocolos.
O scanner lê os XML dos protocolos e gera código Zig automaticamente.

```zig
// build.zig
const std = @import("std");
const Scanner = @import("wayland").Scanner;

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Scanner gera bindings dos protocolos Wayland
    const scanner = Scanner.create(b, .{});

    // Criar módulo do Wayland a partir do código gerado
    const wayland = b.createModule(.{
        .root_source_file = scanner.result,
    });

    // Adicionar protocolos que vamos usar
    scanner.addSystemProtocol("stable/xdg-shell/xdg-shell.xml");

    // Protocolo layer shell (wlr-protocols)
    scanner.addSystemProtocol(
        "wlr-layer-shell-unstable-v1.xml"
    );

    // Informar quais interfaces queremos gerar código
    // O número é a versão máxima suportada
    scanner.generate("wl_compositor", 6);
    scanner.generate("wl_shm", 2);
    scanner.generate("wl_output", 4);
    scanner.generate("wl_seat", 4);
    scanner.generate("zwlr_layer_shell_v1", 4);

    const exe = b.addExecutable(.{
        .name = "nohbar",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });

    // Adicionar módulo wayland para importação
    exe.root_module.addImport("wayland", wayland);

    // Linkar libwayland-client
    exe.root_module.linkSystemLibrary("wayland-client", .{});

    // Linkar pixman para renderização 2D
    exe.root_module.linkSystemLibrary("pixman-1", .{});

    // Linkar fcft para renderização de texto
    exe.root_module.linkSystemLibrary("fcft", .{});

    b.installArtifact(exe);

    // Step para rodar
    const run_step = b.step("run", "Run nohbar");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| {
        run_cmd.addArgs(args);
    }
}
```

### 4.3 Adicionando dependência do zig-wayland

No `build.zig.zon`, adicione:

```zig
.dependencies = .{
    .wayland = .{
        .url = "https://codeberg.org/ifreund/zig-wayland/archive/main.tar.gz",
        .hash = "...",  // zig build --fetch vai preencher
    },
},
```

Ou use `zig fetch --save`:

```bash
zig fetch --save wayland=https://codeberg.org/ifreund/zig-wayland/archive/main.tar.gz
```

### 4.4 Hello World: Conectando ao Wayland

```zig
// src/main.zig
const std = @import("std");
const wayland = @import("wayland");
const wl = wayland.client.wl;
const zwlr = wayland.client.zwlr;

// Contexto que o callback do registry vai acessar
// Em Zig, um const struct não é closure — não captura variáveis do escopo externo.
// O parâmetro data: ?*anyopaque serve para passar estado customizado ao callback.
const Context = struct {
    compositor: ?*wl.Compositor = null,
    shm: ?*wl.Shm = null,
    layer_shell: ?*zwlr.LayerShellV1 = null,
    output: ?*wl.Output = null,
};

pub fn main() !void {
    // 1. Conectar ao compositor
    const display = try wl.Display.connect(null);
    defer display.disconnect();

    // 2. Obter registry
    const registry = try display.getRegistry();
    defer registry.destroy();

    // 3. Contexto + Listener para globals
    var ctx: Context = .{};

    const RegistryListener = struct {
        fn callback(
            reg: *wl.Registry,
            event: wl.Registry.Event,
            data: ?*anyopaque,
        ) void {
            // Cast de volta para o nosso tipo de contexto
            const c: *Context = @ptrCast(@alignCast(data.?));
            switch (event) {
                .global => |global| {
                    // Comparar o nome da interface com o esperado
                    if (std.mem.orderZ(u8, global.interface, wl.Compositor.interface.name) == .eq) {
                        // bind() converte o id do global num objeto tipado
                        c.compositor = reg.bind(
                            global.name,       // id do global
                            wl.Compositor,     // tipo do objeto
                            4,                 // versão máxima que usamos
                        ) catch return;
                    }
                    if (std.mem.orderZ(u8, global.interface, wl.Shm.interface.name) == .eq) {
                        c.shm = reg.bind(global.name, wl.Shm, 1) catch return;
                    }
                    if (std.mem.orderZ(u8, global.interface, zwlr.LayerShellV1.interface.name) == .eq) {
                        c.layer_shell = reg.bind(global.name, zwlr.LayerShellV1, 1) catch return;
                    }
                    if (std.mem.orderZ(u8, global.interface, wl.Output.interface.name) == .eq) {
                        c.output = reg.bind(global.name, wl.Output, 2) catch return;
                    }
                },
                .global_remove => {},
            }
        }
    };

    // Passar &ctx como data para o callback
    _ = registry.setListener(?*anyopaque, RegistryListener.callback, &ctx);

    // 4. Roundtrip para sincronizar — dispara o compositor a enviar a lista de globals
    _ = display.roundtrip();

    // Agora ctx.compositor, ctx.shm, etc. estão inicializados
    std.log.info("Conectado ao Wayland!", .{});
}
```

### 4.5 Entendendo o padrão de listeners

No Wayland, a comunicação é **assíncrona e baseada em eventos**. O padrão em
Zig (via zig-wayland) é:

```zig
// Definir um listener como struct com funções
const MyListener = struct {
    fn onDestroy(_: *SomeObject, event: SomeObject.Event) void {
        // lidar com evento
    }
};

// Registrar o listener — o terceiro arg é o data: ?*anyopaque
obj.setListener(?*anyopaque, MyListener.callback, &ctx);
```

Cada objeto Wayland tem seus próprios eventos. O `Event` type enum encapsula
todos os eventos possíveis daquele objeto.

**Por que o `data: ?*anyopaque`?**

Em Zig, um `const` struct (como `RegistryListener`) **não é closure** — ele
não consegue acessar variáveis mutáveis do escopo externo. Isso é uma
restrição de segurança: o Zig evita captura implícita de estado.

O parâmetro `data` existe para resolver isso: você passa um ponteiro para
o estado que o callback precisa, e dentro dele faz o cast de volta:

```zig
const Context = struct {
    compositor: ?*wl.Compositor = null,
    // ... outros campos
};

var ctx: Context = .{};

// Registrar passando &ctx como data
_ = registry.setListener(?*anyopaque, MyListener.callback, &ctx);

// No callback:
fn callback(_: *wl.Registry, event: wl.Registry.Event, data: ?*anyopaque) void {
    const c: *Context = @ptrCast(@alignCast(data.?));
    // Agora pode acessar c.compositor, etc.
}
```

Isso é o equivalente Zig a passar um ponteiro void* em C.

---

## 5. Criando a Superfície da Barra

### 5.1 O conceito de superfície

Uma **superfície** (wl_surface) é uma área retangular que o compositor vai
desenhar na tela. É como um "canvas" vazio que você preenche com pixels.

### 5.2 Criando a layer surface

```zig
const wayland = @import("wayland");
const wl = wayland.client.wl;
const zwlr = wayland.client.zwlr;

// Context — inicializado via registry bind (seção 4.4)
// Após display.roundtrip(), cada campo contém o objeto correspondente
var ctx: Context = .{};

fn createBar() !void {
    // 1. Criar superfície
    const surface = try ctx.compositor.?.createSurface();
    defer surface.destroy();

    // 2. Criar layer surface
    const layer_surface = try ctx.layer_shell.?.getLayerSurface(
        surface,              // a superfície
        ctx.output,           // qual monitor (null = compositor decide)
        .top,                 // camada
        "nohbar",             // namespace (identificador)
    );
    defer layer_surface.destroy();

    // 3. Configurar geometria
    // Tamanho: 0 altura = compositor decide (baseado no conteúdo)
    // Para barra fixa, definimos altura explicitamente
    layer_surface.setSize(0, 30);  // width=0 (stretch), height=30

    // 4. Âncoras: topo + esquerda + direita = barra horizontal no topo
    layer_surface.setAnchor(.{
        .top = true,
        .left = true,
        .right = true,
        .bottom = false,
    });

    // 5. Exclusive zone: reservar 30px na tela
    layer_surface.setExclusiveZone(30);

    // 6. Keyboard interactivity: none (barra não recebe input de teclado)
    layer_surface.setKeyboardInteractivity(.none);

    // 7. Adicionar listener para eventos do layer surface
    _ = layer_surface.setListener(?*anyopaque, LayerSurfaceListener.callback, null);

    // 8. Commit inicial (sem buffer ainda!)
    surface.commit();

    // 9. Roundtrip para o compositor processar
    _ = display.roundtrip();
}
```

### 5.3 O ciclo configure/ack

O protocolo layer-shell usa um padrão **configure/ack**:

```
Client                    Compositor
  │                           │
  │──── commit() ────────────→│
  │                           │ (compositor calcula tamanho)
  │←── configure(serial, w, h)│
  │                           │
  │──── ack_configure(serial)─→│
  │                           │
  │──── attach buffer ────────→│
  │──── commit() ────────────→│
  │                           │ (barra aparece na tela)
```

O compositor decide o tamanho final baseado nos seus anchors e o tamanho
do monitor. Nós precisamos **acknowledge** esse configure antes de enviar buffers.

```zig
const LayerSurfaceListener = struct {
    fn callback(
        layer_surface: *zwlr.LayerSurfaceV1,
        event: zwlr.LayerSurfaceV1.Event,
        data: ?*anyopaque,
    ) void {
        // data pode conter contexto adicional (render state, etc)
        _ = data;
        switch (event) {
            .configure => |ev| {
                // ev.serial → serial para ack
                // ev.width  → largura final em pixels
                // ev.height → altura final em pixels

                // ACK! Dizemos ao compositor que aceitamos o tamanho
                layer_surface.ackConfigure(ev.serial);

                // Agora podemos renderizar com o tamanho correto
                render(ev.width, ev.height);
            },
            .closed => {
                // Compositor fechou nossa surface (saindo, etc)
                // Limpar e sair
            },
        }
    }
};
```

### 5.4 Multi-monitor

Para suportar múltiplos monitores, você precisa:

1. Escutar por **todos** os `wl_output` no registry
2. Criar **uma barra por output**
3. Reagir a `wl_output` events (scale, geometry, done)

```zig
var bars: std.DoublyLinkedList(Bar) = .{};

const Bar = struct {
    output: *wl.Output,
    surface: ?*wl.Surface = null,
    layer_surface: ?*zwlr.LayerSurfaceV1 = null,
    scale: i32 = 1,
    width: u31 = 0,
    height: u31 = 0,
    configured: bool = false,
    link: std.DoublyLinkedList(Bar).Node = undefined,
};

// No registry listener:
.global => |global| {
    if (std.mem.orderZ(u8, global.interface, wl.Output.interface.name) == .eq) {
        const output = try registry.bind(global.name, wl.Output, 2);

        var bar = try allocator.create(Bar);
        bar.* = .{ .output = output };
        bar.link.data = bar;

        // Registrar listener para output events
        _ = output.setListener(?*anyopaque, outputListener, bar);

        bars.append(&bar.link);
    }
},
```

---

## 6. Renderização com wl_shm e Pixman

### 6.1 Como a renderização funciona

No Wayland, a renderização é **zero-copy via shared memory**:

```
┌─────────────┐     ┌──────────────┐     ┌─────────────┐
│  Seu código  │────→│  Buffer em   │────→│  Compositor  │
│  (desenha)   │     │  shared mem  │     │  (lê e      │
│              │     │  (mmap)      │     │   desenha)   │
└─────────────┘     └──────────────┘     └─────────────┘
```

**O que significa "zero-copy"?**

Sem shared memory, o compositor precisaria **copiar** os pixels da sua memória
para a dele — 2 cópias de memória por frame. Com shared memory, ambos mapeiam
o **mesmo fd** (via `memfd_create` + `mmap`). Você escreve pixels, o compositor
lê da mesma região física. Zero bytes copiados.

```
Sem shared memory (copiar):       Com shared memory (zero-copy):

Seu processo     Compositor       Seu processo     Compositor
┌────────┐     ┌────────┐        ┌────────┐     ┌────────┐
│ pixels │ ──→ │ cópia  │        │ pixels │ ←─→ │ lê da  │
│        │     │ na mem │        │        │mesmo │ mesma  │
└────────┘     └────────┘        └────────┘ endereço memória
    2 cópias                          0 cópias
```

**As 4 etapas fundamentais:**

```
memfd_create  →  mmap  →  desenha pixels  →  createPool  →  createBuffer  →  attach
     │              │                              │               │              │
  cria fd      mapeia na RAM                    diz ao Wayland   diz ao Wayland  envia pro
  anônimo      você escreve                     "esse fd tem     "isso é um      compositor
              direto nele                       memória          retângulo de
                                                compartilhada"   pixels"
```

1. **`memfd_create`** — Cria um arquivo anônimo (sem nome no filesystem) que
   existe só na memória. Retorna um fd que pode ser compartilhado com o
   compositor via Wayland socket.

2. **`mmap`** — Mapeia o fd na memória do processo. Em vez de ler o arquivo
   com `read()`, o kernel dá um ponteiro direto. `MAP.SHARED` garante que
   quando o compositor fizer mmap no mesmo fd, ele veja suas alterações.

3. **`shm.createPool`** — Cria um `wl_shm_pool`, dizendo ao Wayland que aquele
   fd contém memória compartilhada. O pool pode gerar vários buffers sem
   criar novos fds.

4. **`pool.createBuffer`** — Cria um `wl_buffer` com offset, dimensões, stride
   e formato. Quando você faz `surface.attach(buffer)`, o compositor lê a
   memória do fd e desenha na tela.

### 6.2 Criando o buffer via wl_shm

```zig
const linux = std.os.linux;

fn createBuffer(width: u31, height: u31) !struct {
    buffer: *wl.ShmBuffer,
    data: []u8,
} {
    const stride = width * 4; // 4 bytes por pixel (ARGB)
    const size = stride * height;

    // Criar fd anônimo via memfd_create
    const fd = @intCast(linux.memfd_create("nohbar-buffer", 0));
    if (fd < 0) return error.MemfdCreateFailed;

    // Estender o arquivo para o tamanho do buffer
    _ = linux.ftruncate(fd, size);

    // Mapear para a memória do processo
    const data = linux.mmap(
        null,
        size,
        linux.PROT.READ | linux.PROT.WRITE,
        linux.MAP.SHARED,
        fd,
        0,
    );
    if (data == linux.MAP_FAILED) return error.MmapFailed;

    // Criar wl_pool e wl_buffer via wl_shm
    const pool = try shm.createPool(fd, @intCast(size));
    defer pool.destroy();

    const buffer = try pool.createBuffer(
        0,              // offset
        @intCast(width),
        @intCast(height),
        @intCast(stride),
        .argb8888,      // formato: 8 bits por canal
    );

    return .{
        .buffer = buffer,
        .data = @ptrCast(data),
    };
}
```

### 6.3 Formato de pixel: ARGB8888

Cada pixel tem 4 bytes na ordem **ARGB** (em little-endian: B, G, R, A):

```
Byte 0: Blue
Byte 1: Green
Byte 2: Red
Byte 3: Alpha (opacidade)
```

Para criar uma cor:

```zig
fn argb(r: u8, g: u8, b: u8, a: u8) u32 {
    return (@as(u32, a) << 24) |
           (@as(u32, r) << 16) |
           (@as(u32, g) << 8) |
           @as(u32, b);
}

// Exemplo: vermelho opaco
const RED = argb(255, 0, 0, 255);
// Exemplo: branco semi-transparente
const WHITE_50 = argb(255, 255, 255, 128);
```

### 6.4 Desenhando com Pixman

**Pixman** é uma biblioteca de rasterização 2D. Ela faz:
- Preenchimento de retângulos
- Composição alpha
- Renderização de glyphs (texto)

```zig
const pixman = @cImport(@cInclude("pixman.h"));

fn render(data: []u8, width: u31, height: u31) void {
    // Criar imagem Pixman a partir do buffer
    const image = pixman.pixman_image_create_bits(
        .pixman_a8r8g8b8,
        @intCast(width),
        @intCast(height),
        @ptrCast(@alignCast(data.ptr)),
        @intCast(width * 4),  // stride em bytes
    ) orelse return;
    defer pixman.pixman_image_unref(image);

    // Preencher fundo com cor escura
    const bg_color = pixman.pixman_color_t{
        .red = 0x2222 * 0x101,   // Pixman usa 16 bits por canal
        .green = 0x2222 * 0x101,
        .blue = 0x2222 * 0x101,
        .alpha = 0xFFFF,
    };

    _ = pixman.pixman_image_fill_rectangles(
        .pixman_op_src,
        image,
        &bg_color,
        1,
        &[_]pixman.pixman_rectangle16_t{
            .{ .x = 0, .y = 0, .width = @intCast(width), .height = @intCast(height) },
        },
    );
}
```

### 6.5 Enviando o buffer para o compositor

Após desenhar no buffer:

```zig
fn present(surface: *wl.Surface, buffer: *wl.ShmBuffer, scale: i32) void {
    // Informar escala (para monitores HiDPI)
    surface.setBufferScale(scale);

    // Anexar o buffer à superfície
    surface.attach(buffer, 0, 0);

    // Informar que toda a superfície foi danificada (precisa redraw)
    surface.damageBuffer(0, 0, -1, -1);  // -1 = inteiro

    // Commit: enviar para o compositor
    surface.commit();
}
```

### 6.6 Monitor HiDPI

Em monitores HiDPI, o compositor reporta um **scale factor** (geralmente 2).
Precemos:

1. Receber o `wl_output.scale` event
2. Criar buffers com dimensões * scale
3. Chamar `setBufferScale(scale)` antes de attach

```zig
fn outputListener(_: *wl.Output, event: wl.Output.Event, data: *Bar) void {
    switch (event) {
        .scale => |ev| {
            const b: *Bar = @ptrCast(@alignCast(data.?));
            b.scale = ev.factor;
            // Re-criar buffers com novo scale
        },
        .done => {
            // Output totalmente configurado, podemos criar a barra
        },
        else => {},
    }
}
```

---

## 7. Renderização de Texto com fcft

### 7.1 O que é fcft

**fcft** é uma biblioteca leve para renderização de texto que:
- Usa **fontconfig** para encontrar fontes
- Usa **FreeType** para rasterizar glyphs
- Suporta TrueType (.ttf) e OpenType (.otf)
- Retorna glyphs como imagens Pixman (fácil de compor)

### 7.2 Carregando uma fonte

```zig
const fcft = @cImport(@cInclude("fcft.h"));

// Inicializar fcft (chamar uma vez no início)
_ = fcft.fcft_init(.always, false, .err);

// Carregar fonte
// Formato: "family:size=14" ou "monospace:size=12"
const font_name = "monospace:size=14";
const font = fcft.fcft_from_name(
    1,                   // count
    &[_][]const u8{font_name},
    null,                // attrs extras (dpi, etc)
) orelse return error.FontLoadFailed;
defer fcft.fcft_unref(font);
```

### 7.3 Rasterizando glyphs

Para cada caractere do texto:

```zig
fn renderText(
    font: *fcft.Font,
    text: []const u8,
    buffer: pixman.pixman_image_t,
    x: *i32,
    y: i32,
    color: pixman.pixman_color_t,
) !void {
    // Converter UTF-8 para codepoints
    var utf8_view = try std.unicode.Utf8View.init(text);
    var iter = utf8_view.iterator();

    while (iter.nextCodepoint()) |cp| {
        // Rasterizar o glyph
        const glyph = try font.rasterizeCharUtf32(cp, .default);

        // Criar imagem temporária para o glyph
        const glyph_img = pixman.pixman_image_create_bits(
            .pixman_a8,
            @intCast(glyph.width),
            @intCast(glyph.height),
            @ptrCast(glyph.pix.data.ptr),
            @intCast(glyph.width),
        ) orelse continue;
        defer pixman.pixman_image_unref(glyph_img);

        // Criar imagem de cor sólida para o source
        const color_img = pixman.pixman_image_create_solid_fill(&color);
        defer pixman.pixman_image_unref(color_img);

        // Composite: source (cor) + mask (glyph) → destination (buffer)
        _ = pixman.pixman_image_composite32(
            .pixman_op_over,
            color_img,      // source: cor sólida
            glyph_img,      // mask: o glyph (alpha)
            buffer,         // destination: nosso buffer
            0, 0,           // src x, y
            0, 0,           // mask x, y
            x.* + @as(i32, @intCast(glyph.x)),
            y + font.ascent - @as(i32, @intCast(glyph.y)),
            @intCast(glyph.width),
            @intCast(glyph.height),
        );

        // Avançar x pelo advance do glyph
        x.* += @intCast(glyph.advance.x);
    }
}
```

### 7.4 Calculando largura do texto

Para alinhar texto à direita (como o relógio), precisamos saber a largura
antes de desenhar:

```zig
fn textWidth(font: *fcft.Font, text: []const u8) !i32 {
    var width: i32 = 0;
    var last_cp: ?u32 = null;

    var utf8_view = try std.unicode.Utf8View.init(text);
    var iter = utf8_view.iterator();

    while (iter.nextCodepoint()) |cp| {
        const glyph = try font.rasterizeCharUtf32(cp, .default);
        var kern: c_long = 0;

        // Aplicar kerning entre caracteres
        if (last_cp) |prev_cp| {
            _ = font.kerning(prev_cp, cp, &kern, null);
        }

        width += @intCast(kern + glyph.advance.x);
        last_cp = cp;
    }

    return width;
}
```

### 7.5 Layout da barra

```
| Workspace 1 | Workspace 2 | Workspace 3 |  [clock]  |
|←---------- workspace ----------→|←-- right --→|
|←──────────────── width ────────────────────────→|
```

```zig
fn drawBar(bar: *Bar, text: []const u8) !void {
    // Criar buffer
    const buf = try createBuffer(bar.width, bar.height);
    defer buf.deinit();

    // Criar imagem Pixman
    const image = try createPixmanImage(buf.data, bar.width, bar.height);

    // 1. Preencher fundo
    fillRect(image, bg_color, 0, 0, bar.width, bar.height);

    // 2. Desenhar workspaces à esquerda
    var x: i32 = 0;
    for (workspaces.items) |ws| {
        const label = try std.fmt.bufPrint(&buf, "{d}", .{ws.num});
        const w = try textWidth(bar.font, label);

        if (ws.focused) {
            fillRect(image, sel_bg, x, 0, w, bar.height);
            try renderText(bar.font, label, image, &x, y, sel_fg);
        } else {
            fillRect(image, norm_bg, x, 0, w, bar.height);
            try renderText(bar.font, label, image, &x, y, norm_fg);
        }
    }

    // 3. Desenhar relógio à direita
    const clock_text = try getClock();
    const clock_width = try textWidth(bar.font, clock_text);
    const clock_x = bar.width - clock_width - bar.lrpad;
    try renderText(bar.font, clock_text, image, &clock_x, y, norm_fg);

    // 4. Enviar para o compositor
    present(bar.surface, buf.wl_buffer, bar.scale);
}
```

---

## 8. Comunicação com o Sway via IPC

### 8.1 O que é o Sway IPC

O Sway expõe um **socket Unix** que permite:
- Consultar estado (workspaces, janelas, etc)
- Enviar comandos (`swaymsg`)
- Receber eventos (workspace mudou, janela focada)

O socket está em `$SWAYSOCK`.

### 8.2 Formato do protocolo

O protocolo IPC do Sway é simples:

```
┌──────────────┬──────────────┬──────────────┐
│   Magica     │   Payload    │   JSON       │
│   (6 bytes)  │   length     │   content    │
│   "i3-ipc"   │   (4 bytes)  │   (N bytes)  │
└──────────────┴──────────────┴──────────────┘
```

- **Magica**: `i3-ipc\0` (6 bytes)
- **Tamanho**: uint32 little-endian
- **Tipo**: uint32 (1 = command, 2 = get_workspaces, 3 = subscribe, etc)
- **Payload**: JSON

### 8.3 Obtendo workspaces

```zig
const std = @import("std");
const net = std.net;

fn getWorkspaces(allocator: std.mem.Allocator) ![]Workspace {
    // 1. Conectar ao socket do Sway
    const swaysock = std.process.getEnvVarOwned(
        allocator,
        "SWAYSOCK",
    ) catch return error.NoSwaySock;

    const stream = try net_unix.Stream.connectUnix(swaysock);
    defer stream.close();

    // 2. Enviar comando: GET_WORKSPACES (tipo 2)
    const payload = "{}";
    const msg_type: u32 = 2;
    const msg_len: u32 = @intCast(payload.len);

    // Header: "i3-ipc" + len(4) + type(4)
    const header = "i3-ipc";
    try stream.writer().writeAll(header);
    try stream.writer().writeInt(u32, msg_len, .little);
    try stream.writer().writeInt(u32, msg_type, .little);
    try stream.writer().writeAll(payload);

    // 3. Ler resposta
    var magic_buf: [6]u8 = undefined;
    _ = try stream.reader().readAll(&magic_buf);

    const resp_len = try stream.reader().readInt(u32, .little);
    const resp_type = try stream.reader().readInt(u32, .little);
    _ = resp_type;

    const resp_json = try allocator.alloc(u8, resp_len);
    _ = try stream.reader().readAll(resp_json);

    // 4. Parsear JSON
    const parsed = try std.json.parseFromSlice(
        []Workspace,
        allocator,
        resp_json,
        .{},
    );
    defer parsed.deinit();

    return try allocator.dupe(Workspace, parsed.value);
}

const Workspace = struct {
    id: u32,
    num: u32,
    name: []const u8,
    focused: bool,
    visible: bool,
};
```

### 8.4 Escutando eventos (subscribe)

Para reagir a mudanças em tempo real:

```zig
fn subscribeToEvents(stream: net.Stream) !void {
    // SUBSCRIBE = tipo 3
    // Eventos: workspace (32), window (22), etc

    const payload =
        \\{"Subscribe":["workspace","window"]}
    ;
    const msg_type: u32 = 3;
    const msg_len: u32 = @intCast(payload.len);

    try stream.writer().writeAll("i3-ipc");
    try stream.writer().writeInt(u32, msg_len, .little);
    try stream.writer().writeInt(u32, msg_type, .little);
    try stream.writer().writeAll(payload);
}

// Depois, no loop principal:
fn readEvent(stream: net.Stream) !Event {
    var magic_buf: [6]u8 = undefined;
    _ = try stream.reader().readAll(&magic_buf);

    const resp_len = try stream.reader().readInt(u32, .little);
    const resp_type = try stream.reader().readInt(u32, .little);

    const resp_json = try allocator.alloc(u8, resp_len);
    _ = try stream.reader().readAll(resp_json);

    return .{ .type = resp_type, .json = resp_json };
}
```

### 8.5 Usando `swaymsg` como alternativa

Se não quiser implementar o IPC manualmente, pode usar o comando `swaymsg`:

```zig
const std = @import("std");

fn getWorkspacesViaSwaymsg() ![]Workspace {
    const result = try std.process.Child.run(
        .allocator = allocator,
        .argv = &[_][]const u8{ "swaymsg", "-t", "get_workspaces" },
    );
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);

    if (result.term.Exited != 0) return error.SwaymsgFailed;

    // Parsear JSON...
    const parsed = try std.json.parseFromSlice(
        []Workspace,
        allocator,
        result.stdout,
        .{},
    );
    defer parsed.deinit();

    return try allocator.dupe(Workspace, parsed.value);
}
```

> **Nota**: Usar `swaymsg` é mais simples mas menos performático (spawna um processo
> a cada chamada). Para a v1, tudo bem. Depois migrar para IPC direto.

---

## 9. Loop Principal e Eventos

### 9.1 O event loop

Uma barra Wayland precisa processar múltiplas fontes de eventos simultaneamente:

1. **Eventos Wayland** — do compositor (configure, damage, etc)
2. **Eventos IPC** — do Sway (workspace mudou, etc)
3. **Timer** — para atualizar o relógio a cada segundo

Usamos `poll()` (ou `epoll`) para esperar por eventos em múltiplos file descriptors:

```zig
const linux = std.os.linux;

fn eventLoop() !void {
    // FDs que queremos monitorar
    var pfds = [_]linux.pollfd{
        .{ .fd = display.getFd(), .events = linux.POLL.IN, .revents = 0 },  // Wayland
        .{ .fd = sway_stream.handle, .events = linux.POLL.IN, .revents = 0 },  // IPC
        .{ .fd = timer_fd, .events = linux.POLL.IN, .revents = 0 },  // Timer
    };

    while (true) {
        // Enviar comandos pendentes ao compositor
        if (display.flush() != .SUCCESS) return error.FlushFailed;

        // Esperar por eventos (timeout=-1 = infinito)
        while (linux.poll(&pfds, pfds.len, -1) < 0) return error.PollFailed;

        // Processar eventos Wayland
        if (pfds[0].revents & linux.POLL.IN != 0) {
            if (display.dispatch() != .SUCCESS) return error.DispatchFailed;
        }

        // Processar eventos IPC
        if (pfds[1].revents & linux.POLL.IN != 0) {
            const event = try readEvent(sway_stream);
            handleSwayEvent(event);
        }

        // Processar timer (atualizar relógio)
        if (pfds[2].revents & linux.POLL.IN != 0) {
            // Ler o timer para resetar
            var buf: [8]u8 = undefined;
            _ = linux.read(timer_fd, &buf, 8);

            // Atualizar e redesenhar
            try renderBar();
        }
    }
}
```

### 9.2 Criando o timer

Para atualizar o relógio a cada segundo:

```zig
fn createTimer() !linux.fd_t {
    // Criar timerfd
    const fd = linux.timerfd_create(
        linux.CLOCK.REALTIME,
        linux.TFD.NONBLOCK,
    );
    if (fd < 0) return error.TimerfdCreateFailed;

    // Configurar: 1 segundo, repetir a cada 1 segundo
    const spec = linux.itimerspec{
        .it_interval = .{ .sec = 1, .nsec = 0 },
        .it_value = .{ .sec = 1, .nsec = 0 },
    };

    if (linux.timerfd_settime(fd, 0, &spec, null) < 0) {
        return error.TimerfdSettimeFailed;
    }

    return fd;
}
```

### 9.3 Arquitetura completa do event loop

```
┌─────────────────────────────────────────────────┐
│                 EVENT LOOP                       │
│                                                  │
│  poll()                                          │
│    │                                             │
│    ├── WL_DISPLAY.fd ──→ display.dispatch()      │
│    │                      └── layer surface       │
│    │                          configure/closed    │
│    │                                             │
│    ├── SWAY_IPC.fd ───→ readEvent()              │
│    │                     └── workspace/window     │
│    │                         mudou estado         │
│    │                                             │
│    └── TIMER.fd ──────→ getClock()               │
│                          └── renderBar()          │
│                                                  │
│  display.flush()                                 │
└─────────────────────────────────────────────────┘
```

---

## 10. Montando Tudo Junto: A Barra Completa

### 10.1 Estrutura de arquivos sugerida

```
nohbar/
├── build.zig
├── build.zig.zon
├── src/
│   ├── main.zig          → Entry point, event loop
│   ├── wayland.zig       → Conexão Wayland, layer shell
│   ├── render.zig        → Buffer, Pixman, fcft
│   ├── sway.zig          → IPC com Sway
│   └── clock.zig         → Formatação de data/hora
```

### 10.2 Pseudocódigo da main

```zig
pub fn main() !void {
    // 1. Conectar ao Wayland
    const display = try wl.Display.connect(null);
    const registry = try display.getRegistry();

    // 2. Binding dos globals (compositor, shm, layer_shell, outputs)
    // ... (via registry listener)
    _ = display.roundtrip();

    // 3. Carregar fonte
    _ = fcft.fcft_init(.always, false, .err);
    const font = fcft.fcft_from_name(1, &.{"monospace:size=14"}, null);

    // 4. Criar barra para cada output
    for (outputs.items) |output| {
        try createBarForOutput(output, font);
    }

    // 5. Conectar ao Sway IPC
    const sway_stream = try connectSway();
    try subscribeToEvents(sway_stream);

    // 6. Criar timer para o relógio
    const timer_fd = try createTimer();

    // 7. Event loop
    try eventLoop(display, sway_stream, timer_fd);
}
```

### 10.3 Flow de renderização

```
┌─────────────┐
│ Evento       │
│ (timer,      │
│  sway IPC,   │
│  configure)  │
└──────┬──────┘
       │
       ▼
┌─────────────┐
│ Atualizar    │
│ estado       │
│ (workspaces, │
│  clock)      │
└──────┬──────┘
       │
       ▼
┌─────────────┐
│ Criar buffer │
│ (wl_shm)     │
└──────┬──────┘
       │
       ▼
┌─────────────┐
│ Preencher    │
│ fundo        │
│ (Pixman)     │
└──────┬──────┘
       │
       ▼
┌─────────────┐
│ Desenhar     │
│ workspaces   │
│ (fcft+Pixman)│
└──────┬──────┘
       │
       ▼
┌─────────────┐
│ Desenhar     │
│ relógio      │
│ (fcft+Pixman)│
└──────┬──────┘
       │
       ▼
┌─────────────┐
│ attach +     │
│ commit       │
│ (Wayland)    │
└─────────────┘
```

### 10.4 Dicas de performance

1. **Só redesenhar quando necessário** — não a cada frame se nada mudou
2. **Reusar buffers** — não alocar/desalocar a cada render
3. **Evitar allocation no hot path** — usar arena allocator temporário
4. **Compolling** — usar `display.flush()` antes do `poll()` para enviar dados pendentes
5. **Frame pacing** — não renderizar mais rápido que 60fps (desperdício)

### 10.5 Tratamento de erros

```zig
// Wayland pode desconectar a qualquer momento
// Sempre tratar erros de dispatch/flush
if (display.dispatch() != .SUCCESS) {
    // Reconectar ou sair graciosamente
    log.err("Wayland disconnected", .{});
    break;
}

// Sway IPC pode falhar
const stream = net.Stream.connectUnix(swaysock) catch |err| {
    log.err("Cannot connect to Sway IPC: {}", .{err});
    // Continuar sem IPC (barra mostra só relógio)
    null;
};
```

---

## 11. Referências e Recursos

### 11.1 Documentação de protocolos

- **[wayland.app](https://wayland.app/protocols/)** — Todos os protocolos Wayland documentados
- **[wlr-layer-shell](https://wayland.app/protocols/wlr-layer-shell-unstable-v1)** — O protocolo que usamos
- **[wlroots docs](https://wlroots.pages.freedesktop.org/wlroots/)** — Documentação do wlroots

### 11.2 Código de referência

- **[zelbar](https://git.sr.ht/~gbrlsnchs/zelbar)** — Barra simples em Zig (boa referência)
- **[nibar](https://codeberg.org/kkflt/nibar)** — Barra para niri em Zig (mais completa)
- **[walrus-bar](https://github.com/elijahimmer/walrus-bar)** — Barra wlroots em Zig
- **[wlroots/layer-shell.c](https://github.com/swaywm/wlroots/blob/master/examples/layer-shell.c)** — Exemplo em C

### 11.3 Bibliotecas

- **[zig-wayland](https://codeberg.org/ifreund/zig-wayland)** — Bindings Wayland para Zig
- **[fcft](https://codeberg.org/dnkl/fcft)** — Renderização de texto leve
- **[pixman](https://www.pixman.org/)** — Rasterização 2D

### 11.4 Tópicos para estudo

- **Como o Wayland funciona** — https://wayland.freedesktop.org/docs/html/
- **wl_shm** — https://wayland.app/protocols/wayland#wl_shm
- **Arquitetura do Sway** — https://github.com/swaywm/sway/blob/master/README.devel

### 11.5 Próximos passos

Depois da v1 com workspaces + relógio:

1. **Nome da janela focada** — via IPC `get_focused`
2. **Volume** — via `pactl` ou PipeWire
3. **Rede** — via NetworkManager D-Bus
4. **Bateria** — via UPower D-Bus
5. **Tray de apps** — protocolo StatusNotifierWatcher
6. **Multi-monitor** — uma barra por output
7. **CSS-like theming** — config file com cores/fonts
8. **Click handlers** — mouse clicks nos módulos

---

## Glossário

| Termo              | Significado                                                     |
|--------------------|-----------------------------------------------------------------|
| **Compositor**     | Programa que gerencia janelas e desenha na tela (Sway, Hyprland)|
| **Client**         | Programa que se conecta ao compositor (nossa barra, Firefox)   |
| **Surface**        | Área retangular na tela que o compositor desenha               |
| **Layer Surface**  | Superfície especial para componentes shell (barras, overlays)  |
| **wl_shm**         | Protocolo para renderização via shared memory                  |
| **Pixman**         | Biblioteca de rasterização 2D                                  |
| **fcft**           | Biblioteca leve para renderização de texto                     |
| **Buffer**         | Bloco de memória com pixels que o compositor lê               |
| **Global**         | Objeto Wayland disponível para todos os clients                |
| **Registry**       | Interface para descobrir globals disponíveis                   |
| **Configure/Ack**  | Padrão onde compositor decide tamanho e client confirma        |
| **Exclusive Zone** | Espaço reservado pela barra na tela                           |
| **Kerning**        | Ajuste de espaçamento entre pares de caracteres               |
| **IPC**            | Comunicação entre processos (Sway socket)                     |

---

*Documento gerado para o projeto nohbar. Boa sorte!*
