# Desempenho durante streaming

Execute `scripts/aidlc-ui test --suite performance --json`. Consulte `performance.json` no diretório do `runID` e a função `measureStreaming` em [PresentationExecution.swift](../../../../apps/macos/PresentationLab/PresentationExecution.swift).

A medição atual prepara 200 turnos e entrega 1.000 fragmentos ao transcript. Após o aquecimento, coleta cinco amostras em milissegundos e registra a mediana e o pico de memória residente do processo em bytes. O teste verifica texto final e número de mensagens. O pico inclui o restante do processo.

- Compare base e candidata na mesma máquina, configuração de build e carga. Observe as amostras individuais, variação e perda de dados antes de atribuir causa a uma diferença de mediana.
- Se a queixa for atraso de digitação ou rolagem, reproduza no Harness com janela e fluxo controlado. Meça o intervalo entre tecla e atualização visível, p95, travamentos e mudança de foco. Para suspeita de retenção, registre memória após ciclos repetidos de abrir e fechar a conversa.
- Identifique quais medições ocorreram na janela e quais vieram do modelo. Antes de instituir um limite bloqueante, caracterize a variação da base e confirme que um atraso introduzido em ensaio isolado o viola.
