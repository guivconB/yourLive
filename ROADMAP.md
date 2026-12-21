# Roadmap, Correções Mapeadas e Checklist de Validação — YourLive

Este documento centraliza os **próximos passos técnicos** do **YourLive**: correções identificadas na auditoria inicial do código, plano de validação em hardware real (**Galaxy S25 FE** e **Galaxy Tab S10 Lite** em **Android 17 / One UI 9**) e evoluções planejadas de curto e médio prazo.

---

## 1. Correções Técnicas Mapeadas (Prioridade Alta)

Ajustes identificados na revisão do MVP antes de avançar para novas funcionalidades:

- [ ] **Reabrir sessão `Camera2` ao alterar resolução ou FPS no preview**
  - **Arquivos:** `android/app/src/main/kotlin/com/yourlive/your_live/streaming/DualCameraGlCompositor.kt` (`startOrReconfigure` e `reconcileCamerasOnGlThread`)
  - **Causa:** Ao trocar de `720p@30` para `1080p@60` antes de iniciar a live, `reconcileCamerasOnGlThread()` verifica `backDevice == null` e não recria a `CameraCaptureSession`, mantendo a captura na resolução/FPS antigos com upscale.
  - **Solução planejada:** Detectar alteração de `(width, height, fps)` em `startOrReconfigure()` e recriar a sessão da(s) câmera(s) ativa(s) com o novo `Size` e `Range<Int>`.

- [ ] **Evitar recriação da `EGLSurface` do preview ao girar o aparelho durante a live**
  - **Arquivo:** `lib/presentation/controllers/live_controller.dart` (`syncDisplayGeometry`)
  - **Causa:** Quando `isLiveOrConnecting == true` e ocorre rotação, `_configurePreviewInternal()` é chamado desnecessariamente, recriando a superfície de preview e causando uma piscada momentânea (mesmo com o compositor OpenGL já lendo a rotação a cada frame).
  - **Solução planejada:** Retornar imediatamente em `syncDisplayGeometry` durante sessões ativas, mantendo apenas a adaptação responsiva da UI/HUD.

- [ ] **Substituir `WindowManager.defaultDisplay` depreciado por `DisplayManager` / `Activity.display`**
  - **Arquivo:** `android/app/src/main/kotlin/com/yourlive/your_live/streaming/DualCameraGlCompositor.kt` (`currentDisplayRotationDegrees`)
  - **Causa:** `WindowManager.defaultDisplay` via `applicationContext` está depreciado desde a API 30 e pode reportar `ROTATION_0` incorretamente em *Multi-Window*, *Pop-up View* ou **Samsung DeX** no Android 17.
  - **Solução planejada:** Ler a rotação via `DisplayManager.getDisplay(Display.DEFAULT_DISPLAY)?.rotation` e propagar a rotação real da `Activity` via `onConfigurationChanged`.

- [ ] **Migrar `createSurfaceTexture()` para `createSurfaceProducer()` (Impeller / Vulkan)**
  - **Arquivo:** `android/app/src/main/kotlin/com/yourlive/your_live/streaming/StreamSessionCoordinator.kt` (`initializeOrUpdatePreview`)
  - **Causa:** No Flutter 3.50+ com **Impeller (Vulkan)** no Android 17, `SurfaceTextureEntry` usa camada de compatibilidade e pode apresentar tela preta ao retornar do background caso o sistema recicle o buffer da `Activity`.
  - **Solução planejada:** Adotar `textureRegistry.createSurfaceProducer()` com `SurfaceProducer.Callback` (`onSurfaceCleanup` / `onSurfaceAvailable`) para reanexar a superfície de preview automaticamente ao voltar para primeiro plano.

- [ ] **Validar orientação final do `CompositorVideoSource` e reconexão RTMPS em aparelho real**
  - **Arquivo:** `android/app/src/main/kotlin/com/yourlive/your_live/streaming/StreamSessionCoordinator.kt` (`startBroadcast` e `onConnectionFailed`)
  - **Ponto de verificação:** Confirmar no player remoto (YouTube/Twitch/Kick) que não há inversão no eixo Y do OpenGL entre preview local e vídeo encodado, e validar se `stream.getStreamClient().reTry(delayMs, reason, activeEndpointUrl)` reconecta de forma consistente em `rtmps://` ao alternar Wi-Fi ↔ 5G.

---

## 2. Checklist de Validação em Hardware Real (Android 17 / One UI 9)

Testes obrigatórios antes de liberar a primeira versão `release` para uso diário (recomendado testar inicialmente com uma transmissão **Não listada** no YouTube):

- [ ] **Detecção de Dual Camera Concorrente:** confirmar abertura simultânea `BACK` + `FRONT` no **Galaxy S25 FE** e validar comportamento no **Galaxy Tab S10 Lite** (Dual Camera ativa ou fallback gracioso automático para câmera única com aviso no HUD).
- [ ] **Orientação nos 4 ângulos (`0°`, `90°`, `180°`, `270°`):** validar enquadramento em pé, sem corte excessivo e sem distorção tanto no preview local quanto no player remoto (traseira, frontal e Dual PiP).
- [ ] **Inversão (`Fundo ↔ PiP`) e arraste ao vivo:** trocar qual câmera está em tela cheia, mover a janelinha pelos 4 cantos e por arraste tátil durante uma transmissão ativa sem queda de FPS ou desconexão.
- [ ] **Continuidade em Background e Tela Bloqueada:**
  - [ ] Minimizar o app por 2 minutos durante a live e confirmar continuidade de vídeo + áudio no player remoto.
  - [ ] Bloquear a tela por 2 minutos durante a live e confirmar continuidade via `StreamingForegroundService` (`camera|microphone`) + `PARTIAL_WAKE_LOCK`.
  - [ ] Auditar `adb logcat | findstr AudioHardening` para garantir zero bloqueios silenciosos de áudio no Android 17.
  - [ ] Testar o botão **"Encerrar Live"** diretamente na notificação persistente.
- [ ] **Resiliência de Rede:** desligar o Wi-Fi durante a live (forçando transição para 5G) e validar transição `AO VIVO` → `RECONECTANDO` → `AO VIVO`.
- [ ] **Layout Adaptativo / Multi-Window no Tab S10 Lite:** abrir o app em *Split-Screen*, *Pop-up View* e **Samsung DeX**, confirmando transição limpa entre barra inferior e *Studio Deck* lateral sem recriar a `Activity`.

---

## 3. Melhorias de Curto Prazo (Qualidade de Estúdio)

- [ ] **Medidor de Áudio (VU Meter) em tempo real no HUD:** indicador visual de nível de entrada (dB) ao lado do badge de microfone para confirmar captação de áudio antes e durante a live.
- [ ] **Seleção de Microfone Externo (USB-C / Bluetooth) e Filtros de Áudio:** suporte explícito a microfones lapela USB-C / headsets Bluetooth e toggles de cancelamento de eco (`AEC`) e supressão de ruído (`NS`).
- [ ] **Bitrate Adaptativo Automático (ABR) opcional:** integrar `BitrateAdapter` do `RootEncoder` ao callback `onNewBitrate` para reduzir e recuperar o bitrate H.264 dinamicamente em oscilações de rede 4G/5G.
- [ ] **Controles Ópticos da Câmera Principal:** toque no preview para foco e exposição (`AF/AE Metering`), zoom suave (*pinch-to-zoom*) e controle de lanterna/flash para a câmera traseira.
- [ ] **Configuração de Build `Release` (R8/ProGuard + Assinatura Local):** adicionar `android/app/proguard-rules.pro` protegendo as classes do `RootEncoder` e configurar `key.properties` local (fora do Git) para builds de produção mais leves, frios e estáveis em 60 FPS.

---

## 4. Evolução Pós-MVP (Médio Prazo)

- [ ] **Multistream Simultâneo (YouTube + Twitch + Kick):** implementar `AndroidMultiStreamEngine` sobre o contrato `StreamOutputEngine` já desacoplado (`List<StreamDestination>`), utilizando `MultiStream` do `RootEncoder` (encode único H.264/AAC → múltiplos sockets RTMP/RTMPS) ou servidor *Relay* externo.
- [ ] **Perfis Rápidos de Transmissão:** presets salvos pelo criador (ex.: *"Externa 5G — 720p30 3000 kbps"* vs. *"Estúdio Wi-Fi — 1080p60 6000 kbps"*).
- [ ] **Gravação Local Simultânea (`.mp4`):** reaproveitar o mesmo encode H.264/AAC do `GenericStream` (`startRecord`) para salvar backup local sem sobrecarregar CPU/GPU.
