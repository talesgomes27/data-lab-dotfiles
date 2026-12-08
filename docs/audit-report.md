---
archetype: C
stack: Bash + POSIX sh + Python >=3.11 (stdlib) + Chezmoi
project_name: data-lab-dotfiles
gerado_por: audit-and-refactoring-pipeline
data: 2026-12-08
---

# Parecer de auditoria — revisão geral e simplificação

Modo: **auditoria sem edição** (AU-1 e AU-2). Nada da aplicação foi alterado.
Base: `main` em `31e9a29`, árvore limpa. Esforço: padrão (diagnóstico amplo,
sem mudança de contrato).

## Resumo

O projeto é seguro e bem testado, mas **cobra do usuário a complexidade que
resolve internamente**. A instalação pede 3 comandos (mais 2 para o lançador,
com cópia manual de hash), a atualização de ferramentas é um procedimento
manual de backup, e há quatro nomes de comando para duas ações. Dá para cortar
bastante sem afrouxar nenhuma guarda do `AGENTS.md`.

Números: ~4,5 mil linhas de código, 239 testes Bats + 205 unittest, ~6 mil
linhas de documentação (spec 92 KB, VALIDATION 79 KB, plan 56 KB).

## O que fazemos certo

- **Planejar antes de escrever, com hash de aprovação.** `plan`/`diff`/`doctor`
  não gravam estado; `apply` confere o hash duas vezes (antes e dentro do lock).
- **Transações com backup e rollback**, inclusive cadeia inteira (`rollback --all`)
  e poda explícita.
- **Prova de dono** para desinstalar (recibo, lock ou bytes do manifesto): nunca
  remove o que a CLI não criou.
- **Downloads fixados** por versão e SHA-256; `os-release` lido como dado; Python
  da CLI isolado (`-I -B`), imune a `.venv` do projeto.
- **Guardas nascidas de incidentes reais** (R-046/R-047): estado preso a HOME e
  `XDG_CONFIG_HOME`, perfis lembrados não encolhem a HOME.
- **Testes isolados** com HOME/XDG temporários e CI semanal com matriz de distros.
- **Rastreabilidade**: cada regra tem ID (R-*, D-*, N-*) ligado a teste e doc.

## O que ainda erramos

| ID | Arquivo | Severidade | Diagnóstico | Sugestão | Racional |
|---|---|---|---|---|---|
| E1 | `docs/INSTALLATION.md:111-113` | P2 | Manda repetir a mesma seleção de perfis em setup, plan, diff, status, doctor e update; desde o Bloco D os perfis ficam lembrados. README repete ("nos três comandos"). | Dizer: informe `--profile` só no primeiro `setup`. | Doc contradiz o comportamento; o usuário acha que tem de digitar sempre. |
| E2 | `README.md` (Instalação rápida) | P2 | Pede `setup --dry-run`, `setup` e `doctor`; o `setup` já mostra o resumo antes de perguntar e roda `doctor` no fim. | Um comando: `./bin/devshell setup --profile personal,science`. Dry-run vira opção. | Dois dos três comandos são redundantes. |
| E3 | `bootstrap.sh` | P3 | Ponto de entrada que só repassa para `bin/devshell` e, sem argumentos, roda `plan`. Nenhum guia de instalação o usa. | Remover, ou fazer dele o caminho único (sem argumentos → `setup`). | Dois pontos de entrada confundem; o README chama `./bin/devshell`. |
| E4 | `lib/state.py` `main` / `bin/devshell` | P3 | `status` é `plan` com outro rótulo; `update` é `apply`. Quatro nomes, duas ações, mais `setup` por cima. | Manter `status` e `update` como aliases ocultos e documentar só `setup`, `doctor`, `diff`, `rollback`, `uninstall`, `leave`. | Superfície de 12 comandos e ~15 flags para um usuário que precisa de 3. |
| E5 | `lib/artifacts.py:310` | P1 (UX) | Atualizar uv/Chezmoi/Nushell/plugins/fonte quando o manifesto muda de versão falha com "atualize manualmente"; `INSTALLATION.md` descreve um procedimento manual de backup e troca de arquivos. | Ver S2. | É o maior atrito de "atualização": `git pull && setup` não atualiza as ferramentas. |

Nenhum P0. Nenhum defeito de segurança encontrado no que foi lido.

## O que precisamos melhorar (simplificação)

**S1. Tirar o Chezmoi do caminho obrigatório.** As 12 fontes em `dotfiles/` são
estáticas por contrato (`static_sources` recusa templates, scripts e atributos).
`desired_files` já calcula os bytes em Python e o `apply` os grava ele mesmo; o
Chezmoi só renderiza numa HOME temporária para conferir que deu o mesmo
resultado (`chezmoi_render`, `lib/state.py:509`). Ou seja: um download, um piso
de versão (2.62), um componente do perfil `minimal` e um pré-requisito do
`check.sh` para uma verificação que, por construção, não pode divergir.
Proposta: remover `chezmoi` de `minimal.profile` e a chamada de render; manter
`static_sources` como guarda. Exige revisar a ADR 002 (ela mesma admite que o
contrato já restringe o Chezmoi ao mínimo). Ganho: instalação com um passo e um
download a menos, sem mudar nenhum arquivo gerado.

**S2. Atualização de ferramentas provada pelo dono.** O `uninstall` já sabe
provar que um arquivo é da CLI (recibo ou pacote em cache conferido pelo
manifesto). O `install` pode usar a mesma prova: se o arquivo existente é
idêntico ao que a CLI instalou antes, substituí-lo pela versão nova do
manifesto, com backup e o mesmo hash de aprovação. Se a prova falhar, continua
a recusa atual. Assim `git pull && ./bin/devshell setup` atualiza tudo, sem o
procedimento manual. Para uv/Chezmoi/Nushell (hoje em `EXCLUDED` no uninstall)
é preciso gravar recibo também — instalações antigas sem recibo seguem
manuais.

**S3. Lançador dentro do `setup`.** Hoje `devshell` no PATH exige dois comandos
extras e copiar um hash à mão. O `setup` já coordena installs com confirmação
própria; o lançador vira mais uma etapa ("Instalar o comando devshell em
~/.local/bin?"). Depois disso o usuário digita `devshell setup` de qualquer
pasta.

**S4. Fluxo-alvo resultante**

```bash
# instalar (uma vez)
git clone --recurse-submodules https://github.com/talesgomes27/data-lab-dotfiles.git
cd data-lab-dotfiles && ./bin/devshell setup --profile personal,science
# atualizar (de qualquer pasta, com o lançador de S3)
git -C ~/caminho/do/checkout pull && devshell setup
```

A CLI continua sem rodar `git pull` (N-007). O ganho é que `setup` passa a
cobrir também as ferramentas (S2) e o lançador (S3).

**S5. `setup.sh` orquestra via ~12 `python -c` embutidos** que reabrem o mesmo
JSON e chama `bin/devshell` recursivamente (cada chamada refaz detecção de
plataforma, `state-check` e resolução de perfis). Funciona e está testado, mas
é a parte mais difícil de ler. Mover a orquestração para `lib/setup.py`,
deixando em Bash só `read` das confirmações, reduziria código e processos.
Prioridade baixa: refatoração sem ganho para o usuário.

**S6. Documentação pesada para o tamanho do projeto.** 6 mil linhas de docs
para 4,5 mil de código; `spec.md`, `plan.md` e `VALIDATION.md` são registros de
processo, não manuais. Sugestão: mover os três para `docs/dev/` (ou arquivar
blocos concluídos) e deixar na raiz de `docs/` só INSTALLATION, USAGE,
TROUBLESHOOTING e SECURITY, cada um encurtado ao caminho comum.

## O que falta

- **Python 3.10 ou anterior como sistema** (resolvido em 2026-12-08, R-112:
  `DEVSHELL_PYTHON`). A CLI exige `/usr/bin/python3`
  >=3.11 (caminho fixo). Ubuntu 22.04 (3.10) e RHEL 9 (3.9) ficam de fora sem
  mensagem de alternativa. Pelo menos documentar; idealmente aceitar
  `DEVSHELL_PYTHON` apontando para um 3.11+ confiável.
- **Itens já no ROADMAP**, ainda abertos: poda de `launcher-backups` e
  `permission-repairs` (4), Quarto como componente (5), configuração Git
  gerenciada (6), teste Bats da D-020.
- **Desinstalar/atualizar uv, Chezmoi e Nushell** (excluídos do uninstall).
- **Instalação sem Git** (ZIP) não traz o submódulo do template; o `pyinit`
  usa o manifesto, mas o guia poderia dizer isso no README.

## Andamento

- **E1, E2, E3 resolvidos (2026-12-08):** README, INSTALLATION e
  TROUBLESHOOTING dizem que os perfis só são informados no primeiro `setup`; a
  instalação rápida é um comando; `bootstrap.sh` removido (também de
  `check.sh`, `AGENTS.md` e ARCHITECTURE). Registro em `docs/VALIDATION.md`.
- **E4 resolvido:** a ajuda lista `setup doctor diff plan apply ...`; `status`
  e `update` seguem aceitos como sinônimos e saíram dos guias.
- **E5 / S2 resolvidos:** R-090 a R-093 e D-043 na spec. O `install` troca o que
  o recibo prova (sem backup, decisão do usuário), uv/chezmoi/nu gravam recibo
  e o `setup` oferece a atualização.
- **S1 e S3 resolvidos:** ADR 005 / D-044 (Chezmoi fora do `minimal` e da
  aplicação) e R-100 a R-102 (lançador como etapa opcional do setup;
  componente retirado não trava os perfis lembrados).
- **Desinstalar uv, Chezmoi, Nushell (e Starship) resolvido:** R-111 substitui o
  N-014; prova pelo recibo do install ou pelo pacote em cache.

## Ordem sugerida

1. E1, E2, E3 — só documentação/entrada; risco quase nulo.
2. S3 (lançador no setup) — reaproveita `install --component devshell`.
3. S1 (sem Chezmoi) — precisa de decisão sobre a ADR 002.
4. S2 (atualização provada) — a maior, precisa de spec (R-*) e testes de
   interrupção.
5. E4, S5, S6 — limpeza.

## Cobertura e limitações

- Lidos: `bin/devshell`, `bootstrap.sh`, `lib/setup.sh`, `lib/install.sh`,
  `lib/profiles.sh`, `lib/platform.sh`, `lib/uv.sh`, trechos de `state.py`,
  `artifacts.py`, `uninstall.py`, manifests, perfis, CI, ROADMAP, README,
  INSTALLATION, USAGE (parcial), ADR 002.
- **Não lidos a fundo:** `leave.py`, `python_tools.py`, `project.py`,
  `review-manifests.py`, dotfiles de shell e o restante de `state.py`. Achados
  de lógica nesses arquivos não foram procurados.
- Checks: ver seção abaixo. Matriz de containers e `online-smoke.sh` não
  rodados (exigem Docker e rede).

## Resultado dos checks

Comando: `HOME=<scratchpad>/home XDG_CACHE_HOME=<scratchpad>/home/.cache bash scripts/check.sh`
na máquina local (Ubuntu 26.04 x86_64).

ShellCheck, shfmt, Ruff 0.17.3, sintaxe Zsh/Python e 239 Bats passaram, sem
skips; os 205 unittest passaram com a HOME temporária em modo 700 (detalhes e a
tentativa com HOME 775 em `docs/VALIDATION.md`). Matriz de containers, smoke
online e CI não executados.
