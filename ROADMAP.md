# Roadmap Estruturado e Checklist de Validação — YourLive

Este documento centraliza o **estado real da engenharia** e o **planejamento em fases** do **YourLive**: pacote de Estabilização P0 concluído, checklist de validação obrigatória em hardware real (**Galaxy S25 FE** e **Galaxy Tab S10 Lite** em **Android 17 / One UI 9**) e evoluções planejadas para as Fases 1, 2 e 3.

---

## Fase 0 — Estabilização P0 (Concluída em Código)

### Entregas do Commit `21624ef` (Orientação, Sensor/Display e RTMPS YouTube)

- [x] **Reabrir sessão `Camera2` ao alterar resolução ou FPS no preview**
  - **Arquivo:** `android/app/src/main/kotlin/com/yourlive/your_live/streaming/DualCameraGlCompositor.kt` (`startOrReconfigure` e `reconcileCamerasOnGlThread`)
  - **Entrega:** Detecção de alteração real de formato `(longSide, shortSide, fps)` e reconciliação limpa das sessões `Camera2` fora de transmissão ativa, sem reabrir câmeras ao apenas girar entre retrato e paisagem.
- [x] **Evitar recriação da `EGLSurface` do preview ao girar o aparelho durante a live**
  - **Arquivo:** `lib/presentation/controllers/live_controller.dart` (`syncDisplayGeometry`)
  - **Entrega:** Retorno imediato em `syncDisplayGeometry` quando `isLiveOrConnecting == true`, eliminando piscadas no preview enquanto o compositor OpenGL compensa a rotação física em tempo real.
- [x] **Substituir `WindowManager.defaultDisplay` depreciado por `DisplayManager` / `activeDisplayId`**
  - **Arquivos:** `android/app/src/main/kotlin/com/yourlive/your_live/streaming/DualCameraGlCompositor.kt` e `android/app/src/main/kotlin/com/yourlive/your_live/MainActivity.kt`
  - **Entrega:** Propagação do `displayId` real da `Activity` em `onCreate`, `onResume`, `onConfigurationChanged` e `onMultiWindowModeChanged` para leitura precisa de rotação em *Split-Screen*, *Pop-up View* e **Samsung DeX**, além de `CompositorVideoSource.getOrientationConfig()` e endpoint padrão YouTube `rtmps://a.rtmps.youtube.com:443/live2`.

### Entregas do Pacote de Estabilização P0 (Camada Nativa, Flutter, Release e CI)

- [x] **Ciclo de vida seguro do `StreamingForegroundService` (`START_NOT_STICKY` + `stopService`)**
  - **Arquivo:** `android/app/src/main/kotlin/com/yourlive/your_live/streaming/StreamingForegroundService.kt`
  - **Entrega:** Substituição de `START_STICKY` por `START_NOT_STICKY`, encerramento imediato com liberação de `WakeLock` caso `intent == null` ou não exista sessão ativa em `StreamSessionCoordinator` (eliminando risco de serviço zumbi por 12h) e parada via `context.stopService(...)` com limpeza garantida em `onDestroy()` (evitando `BackgroundServiceStartNotAllowedException` no Android 12–17).
- [x] **Thread-safety e serialização de sessão em `StreamSessionCoordinator`**
  - **Arquivo:** `android/app/src/main/kotlin/com/yourlive/your_live/streaming/StreamSessionCoordinator.kt`
  - **Entrega:** Proteção de estado compartilhado com `@Volatile` + `sessionLock` + controle de geração (`sessionGeneration`), substituição de `Thread { ... }.start()` crus por `ExecutorService` single-thread gerenciado (`StreamSessionWorker`) serializando `startStream`, `reTry` e `stopStream`/`release`, e correção de `onCameraWarning(resolvedMode, warning)` sem `"back"` hardcoded.
- [x] **Migração de `createSurfaceTexture()` para `createSurfaceProducer()` (Impeller / Vulkan)**
  - **Arquivos:** `StreamSessionCoordinator.kt` e `DualCameraGlCompositor.kt`
  - **Entrega:** Uso de `TextureRegistry.SurfaceProducer` com `SurfaceProducer.Callback` (`onSurfaceAvailable` / `onSurfaceCleanup`) para reanexar e liberar a `EGLSurface` do preview de forma compatível com **Impeller (Vulkan)** ao alternar background/foreground.
- [x] **Hardening EGL/GLSL, frame pacer monotônico e hot-swap otimizado no `DualCameraGlCompositor`**
  - **Arquivos:** `DualCameraGlCompositor.kt` e `StreamingPureMath.kt`
  - **Entrega:** Validação de `targetSurface` antes de setar flags `frontOpening`/`backOpening`; tratamento de `CameraDevice.StateCallback.onDisconnected` com reconciliação automática ao retomar (`reconcileOnResume()`); checagem estrita de erros EGL (`eglInitialize`, `eglChooseConfig` com fallback para `EGL_RECORDABLE_ANDROID`, `eglCreateContext`) e GLSL (`GL_COMPILE_STATUS`, `GL_LINK_STATUS`, `glDeleteShader`, `glDeleteProgram`, `glDeleteTextures`); redução de `eglMakeCurrent` de 3 para no máximo 2 por frame em foreground; frame pacer monotônico em nanossegundos sem drift em 60 FPS nem rajadas pós-pausa; preservação da sessão da câmera traseira no hot-swap `dual ↔ back` quando `cameraId`, resolução e FPS coincidem.
- [x] **Permissões sem loop infinito e limpeza de parâmetro morto na `MainActivity`**
  - **Arquivos:** `MainActivity.kt`, `StreamOutputEngine`, `AndroidRootEncoderEngine`, `LiveController` e `LiveStudioScreen`
  - **Entrega:** `POST_NOTIFICATIONS` solicitada sem re-disparo infinito quando `CAMERA` + `RECORD_AUDIO` já estão concedidas e notificações foram recusadas; remoção completa do parâmetro morto `displayRotationDegrees`.
- [x] **Otimizações de UI, debounce de Keystore e inicialização paralela no Flutter**
  - **Arquivos:** `live_controller.dart`, `live_studio_screen.dart`, `live_hud_overlay.dart`, `camera_preview_surface.dart`, `studio_controls_bar.dart`, `settings_sheet.dart` e `secure_destination_storage.dart`
  - **Entrega:** Extração de `ValueNotifier`s granulares (`elapsedNotifier`, `bitrateNotifier`, `pipLayoutNotifier`) eliminando rebuilds globais do `Scaffold` a 1Hz e 60Hz; `_StatusPill` animando apenas durante sessão ativa; `syncDisplayGeometry` movido de `build()` para `didChangeMetrics()` / `didChangeDependencies()`; propagação sanitizada de erros em `startLive()`; conexão do `scrollController` da `DraggableScrollableSheet`, debounce de `400ms` com flush imediato no Keystore e sliders persistindo somente em `onChangeEnd`; cache de `Future<SharedPreferences>`, `AndroidOptions(resetOnError: true)` e `Future.wait` em `initialize()`.
- [x] **Build `Release` R8/ProGuard, proteção de Backup Keystore, Testes e CI**
  - **Arquivos:** `android/app/proguard-rules.pro`, `android/app/build.gradle.kts`, `AndroidManifest.xml`, `res/xml/data_extraction_rules.xml`, `test/live_controller_test.dart`, `test/widget_test.dart`, `StreamingPureMathTest.kt` e `.github/workflows/ci.yml`
  - **Entrega:** Minificação R8 + resource shrinking ativos em `release` com assinatura condicional via `android/key.properties` (fallback debug local); `allowBackup="false"` + `dataExtractionRules` protegendo o Keystore; suítes de testes Dart e Kotlin expandidas e workflow GitHub Actions CI configurado.

---

## Checklist de Validação em Hardware Real (Galaxy S25 FE e Galaxy Tab S10 Lite — Android 17 / One UI 9)

Testes obrigatórios em campo antes de liberar a primeira versão `release` para uso diário (recomendado testar inicialmente com uma transmissão **Não listada** no YouTube):

- [ ] **Detecção de Dual Camera Concorrente:** confirmar abertura simultânea `BACK` + `FRONT` no **Galaxy S25 FE** e validar comportamento no **Galaxy Tab S10 Lite** (Dual Camera ativa ou fallback gracioso automático para câmera única com aviso no HUD).
- [ ] **Orientação nos 4 ângulos (`0°`, `90°`, `180°`, `270°`) e enquadramento final no player remoto:** validar enquadramento em pé, sem inversão no eixo Y do OpenGL, sem corte excessivo e sem distorção tanto no preview local quanto no player remoto (YouTube/Twitch/Kick — traseira, frontal e Dual PiP).
- [ ] **Inversão (`Fundo ↔ PiP`), hot-swap `Dual ↔ Traseira` e arraste ao vivo:** trocar qual câmera está em tela cheia, alternar modos e mover a janelinha pelos 4 cantos e por arraste tátil durante uma transmissão ativa sem queda de FPS, piscada preta ou desconexão.
- [ ] **Continuidade em Background, Impeller/Vulkan e Tela Bloqueada:**
  - [ ] Minimizar o app por 2 minutos durante a live, retornar ao primeiro plano e confirmar que o `SurfaceProducer` reanexa o preview sem tela preta e com vídeo + áudio contínuos no player remoto.
  - [ ] Bloquear a tela por 2 minutos durante a live e confirmar continuidade via `StreamingForegroundService` (`camera|microphone`) + `PARTIAL_WAKE_LOCK`.
  - [ ] Simular interrupção de câmera pelo sistema (ex.: chamada ou assistente) e confirmar reconciliação automática ao retomar o estúdio.
  - [ ] Auditar `adb logcat | findstr AudioHardening` para garantir zero bloqueios silenciosos de áudio no Android 17.
  - [ ] Testar o botão **"Encerrar Live"** diretamente na notificação persistente.
- [ ] **Resiliência de Rede RTMPS:** desligar o Wi-Fi durante a live em `rtmps://` (forçando transição para 5G) e validar transição `AO VIVO` → `RECONECTANDO` → `AO VIVO` via `reTry`.
- [ ] **Layout Adaptativo / Multi-Window no Tab S10 Lite:** abrir o app em *Split-Screen*, *Pop-up View* e **Samsung DeX**, confirmando transição limpa entre barra inferior e *Studio Deck* lateral sem recriar a `Activity`.

---

## Fase 1 — Estúdio Pro (Curto Prazo)

- [ ] **Áudio Profissional no HUD e Fontes Externas:**
  - Medidor de áudio (**VU Meter**) em tempo real (dB / clipping) ao lado do indicador de microfone.
  - Seleção explícita de microfone externo (**USB-C** / **Bluetooth**) e toggles de cancelamento de eco (`AEC`) e supressão de ruído (`NS`).
- [ ] **Controles Ópticos Avançados da Câmera:**
  - `Tap-to-Focus` e trava de exposição (`AF/AE Lock`) direto no preview.
  - Zoom contínuo suave (`0.6x–3x` via `CONTROL_ZOOM_RATIO` / *pinch-to-zoom*).
  - Estabilização óptica e de vídeo (`OIS` / `CONTROL_VIDEO_STABILIZATION_MODE_PREVIEW_STABILIZATION`), controle de lanterna traseira e compensação de exposição (`EV`).
- [ ] **Resiliência Inteligente de Rede e Temperatura:**
  - **Bitrate Adaptativo (ABR)** acoplado a `onNewBitrate` / `BitrateAdapter` do `RootEncoder`.
  - Monitoramento proativo de transições Wi-Fi/5G (`ConnectivityManager.NetworkCallback`) e status térmico do SoC (`PowerManager.OnThermalStatusChangedListener`) com alertas preventivos no HUD.
- [ ] **Novos Layouts de Composição na GPU:**
  - Formato de **PiP circular**, proporção selecionável da janela PiP, modo **Split-Screen 50/50** lado a lado/topo-base e guias visuais de *safe zones* no preview local.

---

## Fase 2 — Diferenciais de Criador (Médio Prazo)

- [ ] **Multistream Simultâneo (`MultiStream` do RootEncoder):** transmitir simultaneamente para YouTube + Twitch + Kick reaproveitando um único encode H.264/AAC sobre o contrato `StreamOutputEngine` (`List<StreamDestination>`).
- [ ] **Gravação Local Simultânea (`.mp4`):** salvar backup local de alta qualidade reaproveitando o encode ativo (`startRecord`) sem duplicar carga de GPU/MediaCodec.
- [ ] **Protocolo SRT e Codec HEVC (H.265):** suporte a `srt://` para links móveis instáveis de baixa latência e codificação `H.265` via hardware para maior nitidez por kbps.
- [ ] **Perfis Rápidos e Modo Privacidade / Pausa (`BRB`):** presets salvos pelo criador (ex.: *"Externa 5G 720p30"* vs. *"Estúdio Wi-Fi 1080p60"*) e botão instantâneo *Be Right Back* mantendo o socket RTMP ativo com quadro estático e áudio mutado.
- [ ] **Overlays Gráficos Nativos na GPU (`GL_TEXTURE_2D`):** camada opcional de marca d'água, moldura PNG transparente ou *lower-thirds* composta diretamente no shader OpenGL ES.

---

## Fase 3 — Ecossistema e Automação (Longo Prazo)

- [ ] **Pocket Lock OLED:** cortina preta com desbloqueio por gesto dedicada a transmissões externas no bolso/mochila com tela AMOLED ligada em consumo mínimo.
- [ ] **Controle Remoto Local e Atalhos Físicos:** suporte a botões Bluetooth/gimbal e controle remoto via **WebSocket na rede local** (ex.: **Galaxy Tab S10 Lite** atuando como mesa de corte remota controlando o **Galaxy S25 FE**).
- [ ] **Preflight Check de Conexão:** teste rápido de banda de upload e latência até o servidor de ingest antes de entrar ao vivo.
- [ ] **Leitor de Chat Opcional Zero-OAuth:** sobreposição leve e opcional de mensagens públicas do canal utilizando apenas o identificador público da live, sem exigir login OAuth.
