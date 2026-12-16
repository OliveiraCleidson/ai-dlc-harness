# Renderização e regressão visual

Reduza ao perfil que falhou. Para inspecionar interativamente, abra somente a prévia necessária.

```sh
scripts/aidlc-ui preview markdown.code-long --width 340 --theme dark
scripts/aidlc-ui test --suite rendering permission.pending --width 340 --theme light --json
scripts/aidlc-ui capture markdown.code-long --theme both --json
scripts/aidlc-ui test --suite visual markdown.code-long --width 340 --theme dark --json
```

**Geometria.** Confira as combinações de largura e tema declaradas no catálogo. Compare o conjunto de perfis esperados com o conjunto produzido e procure duplicatas. Inspecione altura, texto, área rolável e controles. Para código longo, a linha deve rolar horizontalmente dentro do bloco e a cópia deve preservar a quebra final.

**Estabilidade.** O executor monta a view em `NSHostingView` com `NSWindow`. Se houver timeout, registre `fittingSize`, tamanho solicitado, `bounds` e escala. Uma altura de 175,5 pt pode estabilizar em 176 pt. Confira a normalização antes de dimensionar e comparar, três leituras consecutivas e a rejeição de dimensões alternantes em [PresentationCoreRegression.swift](../../../../apps/macos/tests/Presentation/PresentationCoreRegression.swift). Não prolongue a espera para esconder uma divergência permanente.

**Comparação.** Use `scripts/aidlc-ui diff <UUID-base> <UUID-candidato> markdown.code-long --width 340 --theme dark` com os UUIDs das capturas. Duas execuções atuais demonstram repetibilidade. Para validar a referência revisada, use a suíte `visual`, que verifica o manifesto e o hash. Um `diff` isolado mede a diferença de imagens.

**Revisão.** Confira PNG, JSON, perfil, versão do macOS e Xcode, arquitetura, escala, hash e revisor em [References](../../../../apps/macos/tests/Presentation/References/). Preserve candidato, referência, máscara e galeria. Separe alteração de dimensões de divergência de pixels. Referência ausente ou perfil incompatível deixa o aceite visual pendente. Nunca promova um candidato automaticamente. Antes de tornar a comparação bloqueante, confirme repetibilidade em ambientes equivalentes e detecção de uma mudança conhecida.
