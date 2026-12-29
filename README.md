# YourLive — Estúdio Nativo de Transmissão RTMP/RTMPS com Dual Camera (PiP) para Android

**YourLive** é um estúdio móvel de transmissão ao vivo em tempo real construído em **Flutter + Kotlin Nativo (OpenGL ES 2.0 / EGL14 + Camera2 + RootEncoder 2.8.2)**, projetado exclusivamente para **Android moderno (Android 17 / API 37 e Samsung One UI 9)**.

O aplicativo permite transmitir ao vivo para **YouTube**, **Twitch**, **Kick** ou qualquer servidor **RTMP/RTMPS customizado** utilizando apenas a URL de ingest e a **Stream Key** privada — sem login OAuth obrigatório, sem servidores intermediários, com criptografia local via **Android Keystore**, suporte primário a **Dual Camera simultânea (Picture-in-Picture acelerado por GPU em um único encoder H.264)** e continuidade total de transmissão em segundo plano ou com a tela bloqueada.

---

## Sumário

1. [Conceito, Motivação e Essência do Projeto](#1-conceito-motivação-e-essência-do-projeto)
2. [Dispositivos Alvo e Conformidade com Android 17 (API 37) / One UI 9](#2-dispositivos-alvo-e-conformidade-com-android-17-api-37--one-ui-9)
3. [A Essência Técnica: Como o Pipeline de Vídeo e Áudio Funciona](#3-a-essência-técnica-como-o-pipeline-de-vídeo-e-áudio-funciona)
   - [Visão Geral do Fluxo de Dados](#31-visão-geral-do-fluxo-de-dados)
   - [Inspeção Real de Hardware Concorrente (`Camera2`)](#32-inspeção-real-de-hardware-concorrente-camera2)
   - [Compositor Dual-Surface em OpenGL ES 2.0 / EGL14](#33-compositor-dual-surface-em-opengl-es-20--egl14)
   - [Matemática de Orientação, Aspect Ratio e Shaders SDF](#34-matemática-de-orientação-aspect-ratio-e-shaders-sdf)
   - [Hot-Swap, Inversão em 0ms e Fallback Gracioso](#35-hot-swap-inversão-em-0ms-e-fallback-gracioso)
   - [Sobrevivência em Background e Tela Bloqueada](#36-sobrevivência-em-background-e-tela-bloqueada)
4. [Arquitetura de Software e Preparação para Multistream](#4-arquitetura-de-software-e-preparação-para-multistream)
   - [Separação em Camadas](#41-separação-em-camadas)
   - [Máquina de Estados da Transmissão e Reconexão](#42-máquina-de-estados-da-transmissão-e-reconexão)
   - [Extensibilidade para Multistream / Relay Externo](#43-extensibilidade-para-multistream--relay-externo)
5. [Destinos RTMP/RTMPS e Segurança Criptográfica das Stream Keys](#5-destinos-rtmprtmps-e-segurança-criptográfica-das-stream-keys)
6. [Especificações de Codificação (H.264 / AAC) e Controles ao Vivo](#6-especificações-de-codificação-h264--aac-e-controles-ao-vivo)
7. [Contrato da Ponte Nativa (`MethodChannel`, `EventChannel` e `TextureRegistry`)](#7-contrato-da-ponte-nativa-methodchannel-eventchannel-e-textureregistry)
8. [Estrutura Completa do Projeto](#8-estrutura-completa-do-projeto)
9. [Stack Tecnológica, Build, Testes e Execução](#9-stack-tecnológica-build-testes-e-execução)
10. [Limites Conscientes do Escopo do MVP e Evolução Pós-MVP](#10-limites-conscientes-do-escopo-do-mvp-e-evolução-pós-mvp)

---

## 1. Conceito, Motivação e Essência do Projeto

Aplicativos móveis tradicionais de live streaming costumam sofrer de quatro problemas estruturais graves no Android:

1. **Dependência excessiva de OAuth e contas intermediárias:** exigem permissões amplas na conta do criador apenas para abrir um socket RTMP que só precisava da *Stream Key*.
2. **Acoplamento do pipeline de câmera à `Activity` de UI:** quando o usuário gira o aparelho, divide a tela (*Split-Screen* / *DeX*), recebe uma ligação, minimiza o app ou bloqueia a tela, a superfície de preview é destruída pela UI, gerando falhas de contexto OpenGL (`GL_OUT_OF_MEMORY` / `GL error 1285`) ou o silenciamento silencioso do microfone e da câmera pelas políticas de privacidade do Android 14–17.
3. **Conflitos e quedas ao alternar ou combinar câmeras:** implementações ingênuas fecham e recriam o pipeline do encoder ao trocar entre câmera frontal e traseira — ou tentam usar dois encoders simultâneos para fazer *Picture-in-Picture*, superaquecendo o SoC e derrubando a conexão RTMP.
4. **Layouts rígidos que quebram em tablets e janelas redimensionáveis:** travam orientação em retrato ou paisagem, distorcendo o preview da câmera em telas grandes.

### A filosofia de engenharia do YourLive

O **YourLive** foi concebido desde a primeira linha com uma premissa central:

> **O pipeline de captura, composição OpenGL e codificação H.264/AAC pertence a um serviço de sistema contínuo (`StreamingForegroundService`), nunca à tela; a interface Flutter é apenas um painel de controle adaptativo e um consumidor visual leve (`GPU Texture`) acoplável e desacoplável a qualquer instante.**

Isso significa que:
- **Entrar ao vivo não reabre as câmeras:** as câmeras já estão abertas e alimentando o compositor OpenGL; iniciar a transmissão apenas anexa a `Surface` do encoder H.264 ao mesmo loop EGL ativo (zero piscada preta).
- **Inverter a câmera principal com a janelinha PiP leva `0ms`:** nenhuma chamada de hardware `Camera2` é disparada — apenas um ponteiro de textura OES é invertido no próximo quadro OpenGL.
- **Bloquear a tela não mata a live:** o compositor para de desenhar na textura da UI do Flutter para economizar GPU, mas continua desenhando ininterruptamente na superfície do encoder H.264 dentro do `ForegroundService` (`camera|microphone`) protegido por `PARTIAL_WAKE_LOCK`.

---

## 2. Dispositivos Alvo e Conformidade com Android 17 (API 37) / One UI 9

O projeto foi calibrado especificamente para dois perfis de hardware Samsung rodando **Android 17 (`compileSdk = 37`, `targetSdk = 37`) com One UI 9**:

| Perfil | Dispositivo de Referência | Características Críticas Tratadas |
| :--- | :--- | :--- |
| **Smartphone** | **Samsung Galaxy S25 FE** | Múltiplas lentes físicas/lógicas no módulo traseiro, orientação natural em retrato, suporte a câmeras simultâneas (`BACK` + `FRONT`) com limites térmicos de ISP, alternância rápida entre retrato e paisagem. |
| **Tablet / Grande Formato** | **Samsung Galaxy Tab S10 Lite** | Tela grande (`sw >= 600dp`), uso frequente em paisagem, *Multi-Window*, *Split-Screen*, *Pop-up View* e **Samsung DeX**, além de verificação obrigatória de suporte real a câmeras concorrentes com fallback automático caso o hardware não exponha ISP duplo simultâneo. |

### Requisitos específicos do Android 17 (API 37) implementados

1. **Mandato de Layout Adaptativo (`sw >= 600dp`):**
   - O Android 17 ignora bloqueios fixos de `android:screenOrientation` e `resizeableActivity="false"` em telas grandes.
   - A `MainActivity` declara `android:resizeableActivity="true"`, **não** impõe `screenOrientation` e trata `configChanges` completos (`orientation|screenSize|smallestScreenSize|screenLayout|density|uiMode...`) para que redimensionamentos em *Split-Screen* ou *DeX* jamais destruam a `Activity`.
   - No Flutter, `AdaptiveMetrics` classifica a janela em tempo real conforme `WindowSizeClass`:
     - **`Compact` (`< 600dp` — ex.: S25 FE em retrato):** preview amplo superior + barra de controles ergonômica inferior + configurações em `ModalBottomSheet` arrastável.
     - **`Medium` / `Expanded` (`>= 600dp` em paisagem ou `>= 840dp` — ex.: Tab S10 Lite ou S25 FE em paisagem):** layout **Studio Deck**, posicionando o preview sem cortes/distorções à esquerda e uma coluna dedicada de controle de estúdio à direita (`304dp`), com configurações em modal centralizado.
2. **Geometria H.264 Estável vs. UI Livre durante a Transmissão:**
   - Servidores RTMP (YouTube, Twitch, Kick) **não permitem alterar a resolução (ex.: de `1280x720` paisagem para `720x1280` retrato) no meio de uma sessão ativa**.
   - **Antes da live (`previewReady`):** girar o aparelho ou redimensionar a janela alterna automaticamente a geometria do frame entre `16:9` (paisagem) e `9:16` (retrato).
   - **Durante a live (`connecting` / `live` / `reconnecting`):** a UI/HUD adapta-se livremente a qualquer rotação ou janela, enquanto o compositor OpenGL mantém a resolução do encoder H.264 fixa na orientação de início da live e compensa a rotação física dos sensores em tempo real para manter a imagem sempre em pé e sem distorção.
3. **Foreground Service `camera|microphone` & Audio Hardening:**
   - O Android 17 endurece o bloqueio de captura em segundo plano (*Background Audio & Camera Hardening*), silenciando streams que não possuam serviço em primeiro plano iniciado em contexto visível (*While-In-Use / WIU*).
   - O `StreamingForegroundService` declara explicitamente `android:foregroundServiceType="camera|microphone"` no manifesto, solicita `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_CAMERA` e `FOREGROUND_SERVICE_MICROPHONE`, e invoca `startForeground(..., FOREGROUND_SERVICE_TYPE_CAMERA or FOREGROUND_SERVICE_TYPE_MICROPHONE)` no exato instante em que o usuário toca em **"Iniciar Live"** com o app visível.
4. **Dupla camada de Wake Lock:**
   - **Tela ativa no estúdio:** `WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON` evita que a tela apague sozinha enquanto o criador monitora o preview/HUD.
   - **CPU e Rede ativas com tela bloqueada:** `PowerManager.PARTIAL_WAKE_LOCK` (`YourLive::StreamingWakeLock`) dentro do `StreamingForegroundService` impede suspensão da CPU caso o próprio usuário bloqueie o aparelho manualmente durante uma transmissão externa.

---

## 3. A Essência Técnica: Como o Pipeline de Vídeo e Áudio Funciona

### 3.1. Visão Geral do Fluxo de Dados

```mermaid
flowchart LR
    subgraph Hardware["Sensores & Áudio (Android Camera2 / AudioRecord)"]
        BackCam["Camera2 Traseira (Wide)"]
        FrontCam["Camera2 Frontal"]
        Mic["MicrophoneSource (PCM)"]
    end

    subgraph GL["Thread Dedicada: DualCamGlThread (EGL14 / OpenGL ES 2.0)"]
        BackOES["SurfaceTexture OES #0"]
        FrontOES["SurfaceTexture OES #1"]
        Shader["Compositor GLSL\n(Center-Crop + Rotação + SDF PiP)"]
        PreviewSurf["EGLSurface #1\n(Flutter SurfaceProducer)"]
        EncoderSurf["EGLSurface #2\n(CompositorVideoSource)"]
    end

    subgraph Encoder["RootEncoder 2.8.2 (GenericStream no Processo/Service)"]
        H264["MediaCodec H.264\n(Hardware AVC)"]
        AAC["MediaCodec AAC-LC\n(44.1kHz Stereo)"]
        Mux["RtmpClient / TLS Socket"]
    end

    subgraph Dest["Ingest Remoto"]
        RTMP["YouTube / Twitch / Kick\n(RTMP 1935 ou RTMPS 443)"]
    end

    BackCam --> BackOES --> Shader
    FrontCam --> FrontOES --> Shader
    Shader -->|"Ativo só com UI visível"| PreviewSurf
    Shader -->|"Ativo 100% da live (mesmo tela bloqueada)"| EncoderSurf
    EncoderSurf --> H264 --> Mux
    Mic --> AAC --> Mux
    Mux --> RTMP
```

### 3.2. Inspeção Real de Hardware Concorrente (`Camera2`)

Em vez de adivinhar se o dispositivo suporta abrir duas câmeras ao mesmo tempo, `CameraConcurrencyInspector.kt` executa uma auditoria completa na inicialização:

1. **Seleção da Lente Principal (Wide):** em smartphones Samsung com múltiplos sensores traseiros (principal, ultrawide, teleobjetiva, macro), filtra `CameraManager.cameraIdList` por `LENS_FACING_BACK` e `LENS_FACING_FRONT`, priorizando os sensores lógicos primários compatíveis com `SurfaceTexture` em resoluções HD/Full HD (`1280x720` / `1920x1080`).
2. **Validação Oficial de Concorrência (`API 30+`):** consulta `CameraManager.getConcurrentCameraIds()` e verifica se existe um conjunto oficial contendo simultaneamente uma câmera traseira e uma câmera frontal. Quando encontrado, utiliza exatamente os IDs homologados pelo fabricante para operação simultânea.
3. **Respeito aos Limites Térmicos e de ISP Concorrente:** na especificação Android Camera2 (`SCALER_MANDATORY_CONCURRENT_STREAM_COMBINATIONS`), operar dois ISPs físicos em paralelo exige fluxos `PRIV` (`SurfaceTexture`) tipicamente limitados a **`1280x720` a `30 FPS`**. Tentar forçar `1080p@60` nas duas câmeras simultaneamente causa erro imediato de configuração de sessão na maioria dos chipsets. Por isso:
   - Em **modo Dual (`dual`)**: os sensores capturam na resolução/FPS concorrente segura reportada pelo hardware (ex.: `1280x720@30fps`) e o compositor OpenGL entrega o canvas final na resolução escolhida para a live (`720p` ou `1080p`), exibindo uma nota técnica transparente no HUD quando há upscale.
   - Em **modo Câmera Única (`back` ou `front`)**: o sensor ativo opera diretamente na resolução (`720p` ou `1080p`) e FPS (`30` ou `60`) nativos solicitados.

### 3.3. Compositor Dual-Surface em OpenGL ES 2.0 / EGL14

`DualCameraGlCompositor.kt` encapsula uma `HandlerThread` exclusiva (`DualCamGlThread`) onde residem tanto o contexto **EGL14** (com flag `EGL_RECORDABLE_ANDROID = 0x3142` obrigatória para superfícies de `MediaCodec`) quanto todos os callbacks da **Camera2** (`CameraDevice.StateCallback`, `CameraCaptureSession.StateCallback` e `OnFrameAvailableListener`).

Manter Camera2 e OpenGL na mesma thread elimina *locks* pesados e corridas de concorrência em `SurfaceTexture.updateTexImage()`.

A cada ciclo monotônico do *frame pacer* (`1_000_000_000 / targetFps` ns):
1. Se o aplicativo está visível em primeiro plano (`!appInBackground`) e há novo quadro ou atualização de PiP/rotação, o contexto EGL torna atual a `previewEglSurface` (conectada ao `TextureRegistry.SurfaceProducer` do Flutter, compatível com Impeller/Vulkan), atualiza as texturas OES (`GL_TEXTURE_EXTERNAL_OES`) pendentes uma única vez na GPU (`updateTexImage()` + `getTransformMatrix()`), desenha a cena composta e executa `eglSwapBuffers`.
2. Se uma transmissão está ativa, o mesmo contexto EGL alterna uma única vez para a `encoderEglSurface` (conectada ao `CompositorVideoSource` do `RootEncoder`, atualizando OES ali mesmo quando em background), desenha a exata mesma cena, carimba o timestamp monotônico de hardware via `EGLExt.eglPresentationTimeANDROID(..., System.nanoTime())` e executa `eglSwapBuffers`.

**Resultado:** o que o criador vê na tela do app é **100% WYSIWYG (pixel-idêntico)** ao que está sendo codificado em H.264, utilizando **apenas um único encoder de vídeo de hardware**.

### 3.4. Matemática de Orientação, Aspect Ratio e Shaders SDF

Um erro clássico em apps Android que misturam `Camera2` e `OpenGL` é aplicar `SENSOR_ORIENTATION` duas vezes e deixar o vídeo deitado ou esticado. O YourLive resolve isso matematicamente no Vertex e no Fragment Shader:

1. **Matriz Nativa `uSTMatrix` + Rotação da Tela (`uDisplayRotation`):**
   - Na arquitetura interna do Android (`Camera3OutputStream`), os buffers enviados pela Camera2 para uma `SurfaceTexture` já embutem metadados `native_window_set_buffers_transform`, fazendo com que `SurfaceTexture.getTransformMatrix(uSTMatrix)` entregue a imagem orientada para a posição natural do dispositivo (`Surface.ROTATION_0`).
   - O Vertex Shader aplica apenas a transformação algébrica exata correspondente ao `Display.rotation` atual (`0°`, `90°`, `180°` ou `270°`) antes de multiplicar por `uSTMatrix`, funcionando tanto em celulares (orientação natural retrato) quanto em tablets (orientação natural paisagem ou retrato).
2. **Center-Crop sem Distorção (`uCropScale`):**
   - Para cada passe de desenho (tela cheia ou sub-retângulo PiP), o compositor compara o *aspect ratio* efetivo do sensor já rotacionado com o *aspect ratio* do `glViewport` alvo e calcula `cropX` e `cropY` em torno do centro UV `(0.5, 0.5)`. Nenhuma imagem jamais é achatada ou esticada.
3. **Janela PiP com Bordas Arredondadas via SDF (*Signed Distance Function*):**
   - No passe da câmera secundária (`uIsPip == 1`), o Fragment Shader calcula a distância euclidiana assinada até uma caixa de cantos arredondados (`roundedBoxSDF`), aplicando `smoothstep` com `GL_BLEND` para recorte *anti-aliased* suave e desenhando uma borda ciano de estúdio (`2px`) diretamente na GPU, sem custo de CPU.

### 3.5. Hot-Swap, Inversão em 0ms e Fallback Gracioso

- **Inverter Fundo ↔ PiP (`swapPipCameras`):** altera apenas a flag booleana `isFrontInPip` em `PipRenderState`. No quadro seguinte (`~16–33ms`), o passe de fundo passa a ler a textura frontal e o passe PiP passa a ler a textura traseira (ou vice-versa). Zero chamadas à API Camera2, zero atraso.
- **Posicionamento nos 4 Cantos ou Arraste Livre (`Touch Drag`):** `CameraPreviewSurface` calcula a caixa exata do frame dentro do widget `Texture` e sobrepõe uma área tátil sobre a janela PiP. O usuário pode escolher um dos 4 cantos rápidos na barra de controles, arrastar a janelinha livremente com o dedo para qualquer coordenada normalizada `(normX, normY)` ou dar duplo toque sobre ela para inverter as câmeras — tudo sincronizado em tempo real com o stream H.264.
- **Hot-Swap em Câmera Única (`Só Traseira` ↔ `Só Frontal`):** fecha a sessão atual e abre a lente oposta dentro da `DualCamGlThread`, enquanto o loop de `renderTick` continua emitindo quadros com timestamps contínuos para o `MediaCodec`, mantendo o socket RTMP/RTMPS intacto.
- **Fallback Duplo (Estático e Dinâmico):**
  1. *Estático:* se `getConcurrentCameraIds()` não retornar suporte simultâneo, a opção `Dual (PiP)` aparece bloqueada com explicação clara e o app opera nativamente em câmera única com hot-swap.
  2. *Dinâmico:* se mesmo anunciando suporte o hardware/ISP falhar ao abrir ou configurar a 2ª câmera em tempo de execução (`onError` / `onConfigureFailed`, ex.: superaquecimento extremo ou política OEM em multi-janela), o compositor fecha apenas a câmera secundária, faz downgrade automático para câmera única sem derrubar a live e envia um aviso instantâneo ao HUD via `EventChannel`.

### 3.6. Sobrevivência em Background e Tela Bloqueada

Quando `WidgetsBindingObserver` detecta `AppLifecycleState.paused` ou `AppLifecycleState.hidden`:
1. O Flutter notifica `setAppInBackground(true)`.
2. `DualCameraGlCompositor` interrompe apenas a renderização na `previewEglSurface` (evitando erros em superfície de UI pausada), mas **mantém `Camera2` + `encoderEglSurface` + `MicrophoneSource` + `RtmpClient` operando normalmente** dentro do processo sustentado pelo `StreamingForegroundService`.
3. Uma notificação persistente permanece visível na barra da One UI 9 indicando o status (`Ao Vivo` / `Reconectando`) com botão de ação direta **"Encerrar Live"** (que finaliza a transmissão com segurança mesmo sem reabrir a tela principal).
4. Ao desbloquear ou voltar ao app (`AppLifecycleState.resumed`), `setAppInBackground(false)` retoma o preview instantaneamente e o cronômetro da live (baseado em `Stopwatch` monotônico) exibe o tempo exato decorrido.

---

## 4. Arquitetura de Software e Preparação para Multistream

### 4.1. Separação em Camadas

O código Dart segue princípios de **Clean Architecture pragmática** com injeção explícita de dependências (facilitando mocks em testes e futura troca do motor de saída):

- **`core/`**: Design System de estúdio (`AppColors`, `AppSpacing` em grid estrito de `8px`, `AppTheme`), utilitários de responsividade (`AdaptiveMetrics` / `WindowWidthClass`) e construtor/validador seguro de URLs RTMP/RTMPS (`RtmpUrlBuilder`).
- **`domain/`**: Modelos imutáveis puros (`StreamPlatform`, `StreamDestination`, `StreamConfig`, `CameraMode`, `PipLayoutConfig`, `DeviceCameraCapabilities`, `BroadcastPhase`, `EngineTelemetryEvent`) e contratos abstratos (`StreamOutputEngine`, `DestinationStorage`).
- **`data/`**: Implementações concretas para Android (`AndroidRootEncoderEngine` via canais nativos e `SecureDestinationStorage` via `FlutterSecureStorage` + `SharedPreferences`).
- **`presentation/`**: Gerenciamento de estado reativo e enxuto com `LiveController` (`ChangeNotifier` para transições estruturais + `ValueNotifier`s granulares `elapsedNotifier`, `bitrateNotifier` e `pipLayoutNotifier` para métricas 1Hz e arraste PiP 60Hz sem rebuilds globais) e widgets modulares adaptativos.

### 4.2. Máquina de Estados da Transmissão e Reconexão

```mermaid
stateDiagram-v2
    [*] --> idle
    idle --> previewReady : Permissões concedidas + OpenGL Texture pronta
    idle --> error : Permissão negada ou falha de hardware
    previewReady --> connecting : Usuário toca "Iniciar Live" (inicia ForegroundService WIU)
    connecting --> live : ConnectChecker.onConnectionSuccess
    connecting --> reconnecting : Falha transitória de rede (até 5 tentativas)
    connecting --> error : ConnectChecker.onAuthError (Stream Key inválida)
    live --> reconnecting : Queda abrupta de Wi-Fi / 5G
    reconnecting --> live : Reconexão bem-sucedida (backoff 2s..12s)
    reconnecting --> error : Esgotou 5 tentativas
    live --> stopping : Usuário toca "Encerrar Live" (ou ação da Notificação)
    reconnecting --> stopping : Usuário cancela reconexão
    stopping --> previewReady : Socket fechado + ForegroundService encerrado
    error --> previewReady : Usuário dispensa erro / corrige Stream Key
```

### 4.3. Extensibilidade para Multistream / Relay Externo

Embora o MVP transmita para **1 destino ativo por vez**, toda a camada de domínio e controlador já opera sobre uma **lista de destinos** (`List<StreamDestination>`):

```dart
abstract interface class StreamOutputEngine {
  bool get supportsMultiDestination;

  Future<void> startBroadcast({
    required List<StreamDestination> destinations,
    required StreamConfig config,
    required bool isLandscape,
  });
  // ...
}
```

Para habilitar **Multistream simultâneo** (ex.: YouTube + Twitch + Kick ao mesmo tempo) em uma fase pós-MVP, **nenhum modelo, storage ou lógica central precisará ser refeito**:
- **Opção A (No dispositivo):** implementar `AndroidMultiStreamEngine` trocando `GenericStream` por `MultiStream` do próprio `RootEncoder` (que reaproveita o **mesmo encode único H.264/AAC** do `CompositorVideoSource` e despacha os pacotes multiplexados para múltiplos `RtmpClient` simultâneos).
- **Opção B (Na nuvem):** apontar o envio único para um servidor relay externo (Nginx-RTMP / MediaMTX / Restream) mantendo consumo mínimo de upload 5G no celular.

---

## 5. Destinos RTMP/RTMPS e Segurança Criptográfica das Stream Keys

### Presets Nativos Incluídos

| Plataforma | URL Padrão (RTMPS Seguro — TLS) | Alternativa RTMP Padrão | Particularidades Tratadas |
| :--- | :--- | :--- | :--- |
| **YouTube** | `rtmps://a.rtmps.youtube.com:443/live2` | `rtmp://a.rtmp.youtube.com/live2` | Chave obrigatória; chips rápidos para alternar entre porta `443` (RTMPS) e `1935` (RTMP). |
| **Twitch** | `rtmps://ingest.global-contribute.live-video.net:443/app` | `rtmp://live.twitch.tv/app` | Chave obrigatória; roteamento automático global via ingest IVS/Twitch. |
| **Kick** | `rtmps://fa723fc1b171.global-contribute.live-video.net:443/app` | *(Somente RTMPS 443)* | Kick utiliza Amazon IVS com URL RTMPS específica do painel do criador; campo editável e persistido individualmente. |
| **Customizado** | `rtmps://` | `rtmp://` | Aceita qualquer servidor compatível (OBS Relay, SRS, MediaMTX, Wowza); *Stream Key* opcional caso já embutida na URL. |

### Proteção das Stream Keys

Uma *Stream Key* equivale a uma senha de publicação direta no canal do criador. O YourLive aplica três barreiras de proteção:
1. **Criptografia em Repouso e Isolamento de Backup:** cada plataforma tem sua chave gravada separadamente via `flutter_secure_storage` (`dest.<platform>.stream_key_secret`, com `AndroidOptions(resetOnError: true)` e debounce de escrita de `400ms` + flush imediato ao trocar aba/fechar), protegida por chaves criptográficas no **Android Keystore** e blindada contra corrupção de restauração via `android:allowBackup="false"` e `dataExtractionRules`, enquanto URLs públicas e preferências de vídeo ficam em `SharedPreferences`.
2. **UI Protegida:** o campo de chave utiliza máscara por padrão (`obscureText`), desabilita sugestões/autocorreção do teclado (`enableSuggestions: false`, `autocorrect: false` — evitando que o teclado memorize a chave no dicionário pessoal) e oferece botão de colagem rápida da área de transferência.
3. **Sanitização de Erros e Logs:** tanto `RtmpUrlBuilder.maskEndpoint` / `RtmpUrlBuilder.sanitizeErrorText` (no Dart) quanto `StreamingPureMath.sanitizeErrorReason` (no Kotlin) removem e mascaram a URL completa e o sufixo secreto de qualquer mensagem de erro de socket antes de enviá-la à interface ou logs.

---

## 6. Especificações de Codificação (H.264 / AAC) e Controles ao Vivo

| Parâmetro | Opções / Valores no MVP | Alterável Durante a Live? | Detalhes de Implementação |
| :--- | :--- | :---: | :--- |
| **Codec de Vídeo** | `H.264 (AVC)` via Hardware `MediaCodec` | — | Keyframe interval (`GOP`) fixo em **`2 segundos`** (exigência oficial de YouTube, Twitch e Kick). |
| **Resolução** | `720p` (`1280x720` / `720x1280`) ou `1080p` (`1920x1080` / `1080x1920`) | Não (travado ao vivo) | Ajusta automaticamente largura/altura conforme retrato ou paisagem no início da transmissão. |
| **Taxa de Quadros (FPS)** | `30 FPS` ou `60 FPS` | Não (travado ao vivo) | Seleciona o `CONTROL_AE_TARGET_FPS_RANGE` mais estável em cada câmera. |
| **Bitrate de Vídeo** | `2500 kbps` a `6000 kbps` (slider + presets `2500`, `3500`, `4500`, `6000`) | **Sim (On-the-Fly)** | Invoca `genericStream.setVideoBitrateOnFly(bps)` imediatamente sem reiniciar o encoder. |
| **Codec de Áudio** | `AAC-LC`, `44.100 Hz`, Estéreo (`2 canais`), `128 kbps` | — | Padrão universal compatível com todos os servidores RTMP/RTMPS. |
| **Mute de Microfone** | `MIC ON` / `MUTADO` | **Sim (Instantâneo)** | Usa `MicrophoneSource.mute()` / `unMute()`, injetando quadros PCM zerados no AAC para nunca quebrar a sincronia A/V da stream. |
| **Modo de Câmera** | `Dual (PiP)`, `Só Traseira`, `Só Frontal` | **Sim (Hot-Swap)** | Alternância ao vivo gerenciada dentro do `DualCameraGlCompositor`. |
| **Composição PiP** | Inverter câmeras, 4 cantos, arraste livre, tamanho (`20%–42%`) e espelhamento frontal | **Sim (Tempo Real)** | Aplicado instantaneamente nos uniforms OpenGL do próximo quadro. |

### Indicadores do HUD Mínimo sobre o Preview
- **Pílula de Status:** `INICIANDO`, `PRONTO`, `CONECTANDO...`, `AO VIVO` (com ponto pulsante e brilho vermelho), `RECONECTANDO (X)` ou `ERRO`.
- **Cronômetro da Live:** formato tabular `HH:MM:SS` imune a pausas de tela.
- **Medidor de Bitrate:** exibe o bitrate alvo em preview e o **bitrate real de upload medido pelo socket** (`onNewBitrate`) a cada segundo durante a transmissão.
- **Indicador e Atalho de Microfone:** estado visual imediato (`MIC ON` verde / `MUTADO` vermelho destacado) clicável para mute rápido.
- **Badge da Plataforma & Formato:** indica destino selecionado (`YouTube`, `Twitch`, `Kick`, `Customizado`), status de preenchimento da chave, resolução/FPS/modo atual e botão de alternância de enquadramento local (`Conter quadro inteiro` vs. `Preencher visualização`).

---

## 7. Contrato da Ponte Nativa (`MethodChannel`, `EventChannel` e `TextureRegistry`)

A comunicação entre Flutter e Kotlin é estritamente tipada e concentrada em dois canais:

### `MethodChannel`: `com.yourlive.app/stream_methods`

| Método | Argumentos Principais | Retorno | Responsabilidade |
| :--- | :--- | :--- | :--- |
| `ensurePermissions` | — | `bool` | Solicita `CAMERA`, `RECORD_AUDIO` e `POST_NOTIFICATIONS` (API 33+, sem re-disparo infinito caso notificações sejam recusadas) em runtime. |
| `initializeOrUpdatePreview` | `width`, `height`, `fps`, `preferredMode`, `pipLayout` | `Map` (`textureId`, `capabilities`, `activeMode`, `previewWidth`, `previewHeight`, `effectiveCaptureNote`) | Inspeciona `Camera2`, cria/reutiliza `TextureRegistry.SurfaceProducer` (com callback de ciclo de vida Impeller/Vulkan) e inicia/reconfigura o compositor OpenGL. |
| `startBroadcast` | `url`, `platformLabel`, `width`, `height`, `fps`, `videoBitrateBps`, `audioBitrateBps`, `audioSampleRate`, `stereo` | `void` | Promove `StreamingForegroundService` (`camera\|microphone` + WakeLock), prepara encoders H.264/AAC e conecta via RTMP/RTMPS. |
| `stopBroadcast` | — | `void` | Encerra socket e encoders, desanexa superfície de encode mantendo preview local vivo e encerra o Foreground Service. |
| `setCameraMode` | `mode` (`"dual"`, `"back"`, `"front"`) | `String` (modo efetivo) | Executa troca ao vivo de modo/lente sem reiniciar o encoder H.264. |
| `updatePipLayout` | `isFrontInPip`, `normX`, `normY`, `scale`, `mirrorFront` | `void` | Atualiza estado do PiP em tempo real na `DualCamGlThread`. |
| `setMicrophoneMuted` | `muted` (`bool`) | `void` | Silencia ou reativa captura PCM no `MicrophoneSource`. |
| `updateVideoBitrate` | `videoBitrateBps` (`int`) | `void` | Ajusta bitrate H.264 em tempo real (`setVideoBitrateOnFly`). |
| `setAppInBackground` | `inBackground` (`bool`) | `void` | Pausa ou retoma `eglSwapBuffers` do preview UI preservando o encode da live e reconciliando câmeras desconectadas ao retomar. |
| `setKeepScreenOn` | `enabled` (`bool`) | `void` | Ativa ou limpa `FLAG_KEEP_SCREEN_ON` na janela da `MainActivity`. |
| `disposeEngine` | — | `void` | Encerra transmissão, fecha câmeras, destrói shaders/texturas/contexto EGL e libera `SurfaceProducer`. |

### `EventChannel`: `com.yourlive.app/stream_events`

Fluxo assíncrono enviado da camada Kotlin (`StreamSessionCoordinator`) para o Flutter (`EngineTelemetryEvent`):
- **`status`**: transições de fase (`connecting`, `live`, `reconnecting`, `previewReady`, `error`), `reconnectAttempt` e `message` sanitizada.
- **`bitrate`**: `bitrateBps` medido em tempo real durante o envio de pacotes RTMP/RTMPS.
- **`audio`**: confirmação sincronizada de `isMuted`.
- **`camera_mode` / `hardware_warning`**: confirmação do `activeCameraMode` e avisos dinâmicos de hardware/fallback (`effectiveCaptureNote`).

---

## 8. Estrutura Completa do Projeto

```text
yourLive/
├── .github/workflows/
│   └── ci.yml                                       # Pipeline GitHub Actions (flutter analyze, flutter test e JUnit Kotlin)
├── android/
│   ├── build.gradle.kts                             # Repositórios Google, MavenCentral e JitPack
│   ├── settings.gradle.kts                          # AGP 9.3.1 + Kotlin 2.4.20
│   └── app/
│       ├── build.gradle.kts                         # compileSdk = 37, targetSdk = 37, R8/ProGuard release + signing condicional
│       ├── proguard-rules.pro                       # Regras R8 protegendo RootEncoder, Keystore e ponte nativa
│       ├── src/main/
│       │   ├── AndroidManifest.xml                  # Permissões API 37, allowBackup=false, Activity adaptativa e Service
│       │   ├── res/xml/data_extraction_rules.xml    # Exclusão de backup/transferência D2D para proteção do Keystore
│       │   └── kotlin/com/yourlive/your_live/
│       │       ├── MainActivity.kt                  # Registro dos canais Flutter, SurfaceProducer, permissões e WakeLock UI
│       │       └── streaming/
│       │           ├── CameraConcurrencyInspector.kt # Auditoria Camera2 (getConcurrentCameraIds, lentes wide, tamanhos/FPS)
│       │           ├── DualCameraGlCompositor.kt    # Compositor EGL14 / OpenGL ES 2.0 Dual-Surface + Shaders SDF PiP
│       │           ├── CompositorVideoSource.kt     # VideoSource customizado plugado ao GenericStream do RootEncoder
│       │           ├── StreamSessionCoordinator.kt  # Coordenador thread-safe de sessão RTMP/RTMPS, reconexão e telemetria
│       │           ├── StreamingForegroundService.kt # ForegroundService START_NOT_STICKY (camera|microphone) e WakeLock
│       │           └── StreamingPureMath.kt         # Helpers puros de sanitização, seleção de captura, crop e frame pacing
│       └── src/test/kotlin/com/yourlive/your_live/streaming/
│           └── StreamingPureMathTest.kt             # Testes unitários Kotlin na JVM (JUnit 4)
├── lib/
│   ├── main.dart                                    # Bootstrap edge-to-edge sem travar orientação do sistema
│   ├── app.dart                                     # Injeção de dependências (Engine + Storage -> LiveController)
│   ├── core/
│   │   ├── theme/
│   │   │   └── app_theme.dart                       # Tokens visuais OLED, cores de status/plataformas e grid 8px
│   │   └── utils/
│   │       ├── responsive_layout.dart               # WindowWidthClass (Compact, Medium, Expanded) e AdaptiveMetrics
│   │       └── rtmp_url_builder.dart                # Validação, concatenação limpa, mascaramento e sanitização de erros
│   ├── domain/
│   │   ├── interfaces/
│   │   │   ├── destination_storage.dart             # Contrato de persistência segura
│   │   │   └── stream_output_engine.dart            # Contrato de saída desacoplado (pronto para Multistream)
│   │   └── models/
│   │       ├── camera_mode.dart                     # CameraMode, PipCornerPreset, PipLayoutConfig, DeviceCameraCapabilities
│   │       ├── stream_config.dart                   # StreamResolution (720p/1080p) e StreamConfig (FPS, Bitrate H.264/AAC)
│   │       ├── stream_destination.dart              # Modelo individual de destino RTMP/RTMPS
│   │       ├── stream_platform.dart                 # Presets YouTube, Twitch, Kick e Customizado
│   │       └── stream_telemetry.dart                # BroadcastPhase e EngineTelemetryEvent
│   ├── data/
│   │   ├── engine/
│   │   │   └── android_root_encoder_engine.dart     # Cliente Flutter dos canais nativos Kotlin
│   │   └── storage/
│   │       └── secure_destination_storage.dart      # Criptografia Android Keystore (resetOnError) + SharedPreferences em cache
│   └── presentation/
│       ├── controllers/
│       │   └── live_controller.dart                 # Máquina de estados, ValueNotifiers granulares, hot-swap e ciclo de vida
│       ├── screens/
│       │   └── live_studio_screen.dart              # Layout adaptativo principal (Coluna Compacta vs. Studio Deck Lateral)
│       └── widgets/
│           ├── camera_preview_surface.dart          # Renderização GPU Texture + gesto 60Hz de arrastar/inverter sobre o PiP
│           ├── live_hud_overlay.dart                # Status pulsante sob demanda, tempo, bitrate real, mic e alertas
│           ├── settings_sheet.dart                  # Modal/BottomSheet com scroll acoplado e debounce de escrita no Keystore
│           └── studio_controls_bar.dart             # Barra/Deck de controle de modos Dual/Single, cantos PiP, mic e Live CTA
├── test/
│   ├── live_controller_test.dart                    # Testes unitários de reconexão, sanitização, mute, bitrate e notifiers
│   └── widget_test.dart                             # Testes de widget (RTMPS, Dual PiP, rotação em live e SettingsSheet)
└── pubspec.yaml                                     # Dependências enxutas: material_ui, flutter_secure_storage, shared_preferences
```

---

## 9. Stack Tecnológica, Build, Testes e Execução

### Requisitos de Ambiente
- **Sistema Operacional Alvo:** Android 10+ (`minSdk = 29`), otimizado e compilado contra **Android 17 (`compileSdk = 37` / `targetSdk = 37`)** — *nota: Dual Camera concorrente requer API 30+ e suporte de hardware exposto pelo fabricante*.
- **Flutter SDK:** `3.50+` (Dart `3.14+`, utilizando `package:material_ui/material_ui.dart`)
- **Toolchain Android:** Android Gradle Plugin `9.3+`, Kotlin `2.4+`, JDK `17`
- **Engine Nativa de Streaming:** `com.github.pedroSG94.RootEncoder:library:2.8.2` (via JitPack)

### Comandos Principais

```powershell
# 1. Instalar dependências Dart
flutter pub get

# 2. Validar análise estática (zero avisos/erros)
flutter analyze

# 3. Executar suíte de testes unitários e de interface adaptativa (Dart + Kotlin JVM)
flutter test
cd android; ./gradlew testDebugUnitTest; cd ..

# 4. Executar diretamente em um Galaxy S25 FE ou Galaxy Tab S10 Lite conectado (USB ou Wireless Debugging)
flutter run

# 5. Gerar APK de Debug ou Release
flutter build apk --debug
flutter build apk --release
```

### Como Realizar sua Primeira Transmissão
1. Abra o **YourLive** no dispositivo e conceda as permissões de **Câmera**, **Microfone** e **Notificações**.
2. Verifique o modo de câmera ativo na barra de controles:
   - Se o aparelho suportar câmeras simultâneas, o modo **Dual (PiP)** estará ativo (arraste a janelinha no preview, escolha um dos 4 cantos ou toque em **Inverter**).
   - Caso contrário, utilize **Só Traseira** ou **Só Frontal** com o botão rápido de **Hot-Swap**.
3. Toque no botão de **Ajustes & Key** (ícone de controles):
   - Escolha **YouTube**, **Twitch**, **Kick** (lembrando de colar a *Stream URL* RTMPS específica da sua conta Kick) ou **Customizado**.
   - Cole sua **Stream Key** privada (ela será salva automaticamente com criptografia no Keystore).
   - Selecione a resolução (`720p` ou `1080p`), FPS (`30` ou `60`) e bitrate inicial (`2500`–`6000 kbps`).
4. Volte ao estúdio e toque em **Iniciar Live**. Acompanhe o indicador mudar de `CONECTANDO...` para `AO VIVO` e monitore o bitrate real e o microfone pelo HUD.

---

## 10. Limites Conscientes do Escopo do MVP e Evolução Pós-MVP

Para manter o MVP enxuto, ultraestável e focado na qualidade da transmissão:
- **Fora do escopo atual:** suporte a iOS, fluxos de login OAuth, leitura de chat na tela, alertas de inscritos/doações, overlays gráficos/imagens externas e gravação simultânea em arquivo `.mp4` local.
- **Próximos passos naturais facilitados pela arquitetura atual:**
  1. **Multistream Simultâneo:** implementar `AndroidMultiStreamEngine` sob a interface `StreamOutputEngine` já existente para transmitir simultaneamente para YouTube + Twitch + Kick com um único encode H.264.
  2. **Adaptador Automático de Bitrate (ABR):** acoplar `BitrateAdapter` do `RootEncoder` a `onNewBitrate` para reduzir e recuperar o bitrate H.264 automaticamente em oscilações severas de rede móvel 4G/5G.
  3. **Controles Ópticos Avançados:** toque para foco/exposição (`AF/AE Metering`), lanterna traseira e zoom contínuo suave na câmera principal.

> Para acompanhar as correções técnicas mapeadas, o checklist de validação em hardware real (Galaxy S25 FE e Galaxy Tab S10 Lite) e o planejamento detalhado de curto e médio prazo, consulte [ROADMAP.md](./ROADMAP.md).
