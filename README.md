# Planilha Excel / CSV para Firecast (SDK 3.7b)

Ficha em formato de planilha interativa para **RRPG Firecast**, inspirada no **Excel** e **Google Sheets**, com suporte a múltiplas abas, fórmulas, tema Claro/Escuro, cache local rápido no VHD e importação/exportação de arquivos reais.

---

## Recursos Principais

- **Importação e Exportação (2 sentidos)**:
  - **`.xlsx` (Excel moderno)**: lê e gera arquivos `.xlsx` com múltiplas abas, textos, números e fórmulas.
  - **`.xml` (Excel XML Spreadsheet 2003)**: lê e gera XMLs multi-aba do Excel.
  - **`.csv` / `.tsv`**: detecção automática de delimitador (`,`, `;`, `\t`), remoção de BOM e conversão automática de ANSI/Windows-1252 para UTF-8.
  - **Copiar & Colar direto do Excel (`Ctrl+C` / `Ctrl+V`)**: cole tabelas inteiras direto da área de transferência.
- **Múltiplas Abas**: crie, renomeie, alterne e exclua abas no rodapé (`+ Aba`, `- Aba`, `Renomear`), com suporte a fórmulas entre abas (ex: `=Planilha2!A1` ou `=SOMA(Inventario!B2:B10)`).
- **Fórmulas em Português e Inglês**:
  - `SOMA` / `SUM`, `MEDIA` / `AVERAGE`, `MIN`, `MAX`, `CONT` / `COUNT`, `SE` / `IF`, `ARRED` / `ROUND`, `ABS`, `RAIZ` / `SQRT`, `POTENCIA` / `POWER`, `LOG10`.
  - Operadores `+`, `-`, `*`, `/`, `^`, `&` (concatenação) e comparações `=`, `<>`, `<`, `>`, `<=`, `>=`.
- **Formatação e Edição**:
  - Seleção de intervalos (`A1:C5`) por arraste do mouse ou `Shift + Setas`, com **Auto-Resumo** (`Soma | Média | Cont`) na barra superior.
  - Negrito (`Ctrl+B`), cores de fundo e texto (`Cores ▾`), alinhamento (`Alinhar ▾`), mesclagem de células (`Mesclar`) e largura ajustável por coluna (arrastando a borda do cabeçalho ou `-Larg` / `+Larg`).
  - **Tema Claro / Escuro** persistido automaticamente.
- **Integração RPG (Rolar no Chat)**:
  - Selecione uma célula e clique em **Rolar**:
    - Número `N`: rola `1d20 + N` (ou `1d20 - N`).
    - Expressão de dados (ex: `2d6+3`, `d20`): rola diretamente no chat da mesa.
    - Texto: envia o conteúdo ao chat.
- **Performance e Sincronização (VHD + NDB)**:
  - Edições rápidas salvas em cache local no VHD, com auto-save para a nuvem (NDB) a cada 60 segundos, ao fechar a ficha (`onHide`) ou manualmente em **Salvar (`Ctrl+S`)**, usando merge 3-way por célula para evitar perda de dados entre Mestre e Jogador.

---

## Atalhos de Teclado

| Atalho | Ação |
| --- | --- |
| `← ↑ → ↓` | Mover seleção |
| `Shift + Setas` | Selecionar intervalo |
| `Tab` / `Shift+Tab` | Próxima coluna / coluna anterior |
| `Enter` ou `F2` | Editar célula selecionada |
| `Esc` | Cancelar edição |
| `Delete` / `Backspace` | Limpar células selecionadas |
| `Home` / `Ctrl+Home` | Ir para coluna `A` / ir para `A1` |
| `PageUp` / `PageDown` | Saltar 15 linhas para cima / baixo |
| `Ctrl+C` / `Ctrl+X` / `Ctrl+V` | Copiar / Recortar / Colar |
| `Ctrl+Z` / `Ctrl+Y` | Desfazer / Refazer |
| `Ctrl+D` / `Ctrl+R` | Preencher para baixo / para direita |
| `Ctrl+B` | Negrito |
| `Ctrl+F` | Localizar texto/valor |
| `Ctrl+S` | Salvar na nuvem (NDB) |

---

## Instalação e Empacotamento (Desenvolvedores)

1. Instale no Firecast local usando o RDK:
   ```powershell
   rdk i
   ```
2. Para gerar o pacote `.rpk` de distribuição (`rdk p`), **mantenha fora da pasta final** diretórios auxiliares pesados como `docs/` e `examples/` (deixe apenas `module.xml`, `lua/`, `sheet/` e `sdk/`) para que o `.rpk` fique leve.
3. Arquivos de exemplo para testar importação e exportação estão em `examples/` (`ficha_exemplo.xlsx`, `ficha_exemplo.xml`, `ficha_exemplo.csv`, `ficha_exemplo.tsv`).
