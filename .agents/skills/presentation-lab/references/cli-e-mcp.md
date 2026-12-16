# CLI e MCP local

Execute na raiz do projeto. O [wrapper](../../../../scripts/aidlc-ui) compila o scheme de desenvolvimento. `preview` abre uma janela. `capture` produz candidatos. `test` executa as verificações da suíte. Use `help` para conferir a sintaxe da revisão.

| Comando | Alcance atual |
| --- | --- |
| `scripts/aidlc-ui test --suite core --json` | Casos Markdown. `apps/macos/tests/verify-headless.sh presentation-core` também verifica o catálogo e a estabilidade de layout |
| `scripts/aidlc-ui test --suite rendering --json` | Todos os perfis do catálogo. Use `rendering question` para filtrar |
| `scripts/aidlc-ui test --visual --json` | Por padrão, referências de `markdown.code-long` |
| `scripts/aidlc-ui test --suite interaction --json` | Cenários marcados com interação. Confirme os IDs em `cases` |
| `scripts/aidlc-ui test --suite replay --json` | Verificação da interrupção em `transcript.interrupted` |
| `scripts/aidlc-ui test --suite performance --json` | Carga sintética de `transcript.composed` |

`python3 scripts/check.py --explain` mostra a seleção. `--json` também é apenas inspeção no seletor. Para executar verificações selecionadas, use `python3 scripts/check.py --layer presentation` ou `--layer presentation-gui` conforme o caso. Confira as camadas do [workflow](../../../../.github/workflows/checks.yml) antes de atribuir cobertura gráfica ao CI.

## Inspeção por um agente

Se o servidor local estiver configurado, prefira as ferramentas para consultar uma fixture. A entrada stdio é o caminho absoluto do wrapper com argumento `mcp`. Consulte [presentation_mcp.py](../../../../scripts/presentation_mcp.py) para esquemas e limites.

- `list_scenarios` aceita `filter`. `inspect_scenario` recebe `scenario`.
- `capture_scenario` recebe um ID, `width` inteiro e `theme` único. `compare_captures` usa o mesmo perfil e os UUIDs locais em `reference` e `candidate`.
- `replay_scenario` reconstrói até `step`. Para executar asserções da suíte inteira, use a CLI.
- `python3 apps/macos/tests/Presentation/verify_mcp.py` verifica paridade de inspeção e replay e recusa entradas indevidas. Se mudou captura ou comparação, inclua um par válido e confira os relatórios.

O servidor aceita identificadores controlados. Não envie comandos arbitrários, caminhos externos nem pedidos de aprovação de imagens. A inspeção MCP de desenvolvimento e o host de MCP Apps no chat são integrações distintas.
