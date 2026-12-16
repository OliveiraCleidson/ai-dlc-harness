# Cenários e fixtures

1. Consulte `scripts/aidlc-ui list --json`. O seletor aceita um ID exato ou o valor de `surface`. Por exemplo, `tool-app.inspect` pertence à família `toolApp`. O prefixo textual nem sempre equivale à família.
2. Em [PresentationScenarios.swift](../../../../apps/macos/tests/Presentation/PresentationScenarios.swift), registre ID estável, versão, entrada sintética, larguras e expectativa independente. Cubra um uso normal e um limite que altere o resultado. Declare `interaction` quando existir um gesto automatizado. Para uma interação nova, implemente também o despacho em [PresentationExecution.swift](../../../../apps/macos/PresentationLab/PresentationExecution.swift).
3. Reutilize o componente do Harness em `LabSurface` de [PresentationLab.swift](../../../../apps/macos/PresentationLab/PresentationLab.swift). Injete coletores de intenções em lugar de área de transferência, rede ou gravações pessoais. Separe variações de exploração visual dos casos que reproduzem dados do provedor.
4. Confira a associação aos targets no [projeto Xcode](../../../../apps/macos/AIDLC.xcodeproj/project.pbxproj) e as fontes de [verify-headless.sh](../../../../apps/macos/tests/verify-headless.sh). Mantenha catálogo, contratos de teste e referências fora do pacote Release do Harness.
5. Verifique se o [seletor](../../../../scripts/check.py) alcança a família alterada. Simule os caminhos do componente, contrato e referência separadamente. Se a seleção mudar, cubra a invocação efetiva em [test_check.py](../../../../scripts/test_check.py).

```sh
python3 scripts/check.py --explain --paths apps/macos/AIDLC/Conversations/Presentation/ChatQuestionCard.swift
python3 scripts/check.py --explain --paths apps/macos/tests/Presentation/Contracts/codex-question-v1.json
python3 scripts/test_check.py
```

Para o cartão, procure renderização e interação de perguntas, seleção visual e fixture Codex. Para o JSON compartilhado, confirme Go e Swift. Uma seleção visual pode terminar com aviso de referências pendentes.
