---
projeto: data-lab-dotfiles
arquetipo: {principal: automacao}
stack: [bash, python-stdlib, chezmoi, uv, github-actions]
versao_spec: 17
atualizado_em: 2026-11-12
gerado_por: pre-code-pipeline
---

# Spec: histórico de transações, CI agendado, lock das ferramentas uv, setup simplificado e retirada de órfãos

## Contexto

A CLI `devshell` aplica dotfiles com journal e backup em
`$XDG_STATE_HOME/devshell/transactions/ID`, mas não mostra o histórico e nunca
apaga backups, que guardam cópias privadas dos dotfiles originais. A matriz de
containers e o smoke online só rodam por disparo manual. As ferramentas
Python (`manifests/python.json`) fixam a versão raiz, mas as dependências
transitivas são resolvidas a cada instalação, lacuna admitida em
`docs/SECURITY.md`. Público: quem mantém e usa o Data Lab em Linux.

Fatos observados (2026-11-09):

- Transações locais: 13, todas `committed`, numa cadeia linear por
  `previous_latest`, 144 KiB. Os manifestos têm `files`, `previous_latest`,
  `previous_registry` e `status`, sem data de criação.
- `uv tool install` (0.13.5) ignora os hashes de `--constraints` e de
  `--with-requirements`, mesmo com `UV_REQUIRE_HASHES=1` (Q-001, teste offline).
  `uv pip install --require-hashes -r LOCK` recusa hash errado e dependência
  ausente do lock; `uv pip sync --require-hashes` recusa hash errado, mas
  instala sem a dependência ausente.
- O uv grava o caminho da venv nos executáveis: a venv não pode ser montada num
  diretório temporário e renomeada depois.
- Hoje ruff, pre-commit e ipython estão em `~/.local/share/uv/tools`, com
  symlinks em `~/.local/bin`; o mesmo `uv tool` guarda outras ferramentas do
  usuário, fora do Data Lab.
- GitHub Actions: `schedule` usa cron POSIX em UTC, roda só na branch padrão,
  é desativado após 60 dias sem atividade em repositório público, e a
  notificação de falha vai para quem modificou o cron por último.

## Requisitos

**Histórico e poda de transações**

### R-001 Listar transações
- Enunciado: `devshell rollback --list` mostra todas as transações registradas.
- Critério: Dada uma HOME temporária com três aplicações seguidas e um rollback,
  Quando `rollback --list --json` roda, Então cada transação aparece com `id`,
  `status`, número de arquivos, `created` (ou `null` nas antigas) e posição na
  cadeia a partir de `latest` (`0` para a atual, `null` fora da cadeia), com
  saída 0. Sem transações, a saída é 0 com lista vazia. Nenhum arquivo ou
  diretório é criado (conferido com `find "$HOME"` antes e depois). Uma
  entrada inválida (diretório sem manifesto, manifesto ilegível, nome fora do
  padrão, symlink, temporário `.devshell-*`) aparece com `status: "invalida"`
  e o motivo, sem abortar a listagem.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/history.bats::R-001 lista transações com status, cadeia e sem criar estado; tests/history.bats::R-001 entrada inválida aparece na listagem sem abortar; tests/history.bats::R-001 listagem marca symlink, nome inválido e temporário

### R-002 Data de criação nas novas transações
- Enunciado: transações novas registram a criação em UTC, ISO 8601.
- Critério: Dado um `apply` aprovado, Quando o manifesto é lido, Então contém
  `created` com fuso `Z`; manifestos antigos sem o campo continuam aceitos por
  `rollback`, `rollback --list` e `doctor`.
- Prioridade: média
- Estado: verificado
- Evidência: tests/history.bats::R-002 transação nova registra created em UTC; tests/history.bats::R-002 manifesto antigo sem created continua aceito; tests/history.bats::R-002 doctor aceita manifesto antigo sem created

### R-003 Plano de poda sem escrita
- Enunciado: `devshell rollback --prune --keep N` sem `--approve` mostra o
  plano e o hash de aprovação, sem alterar nada.
- Critério: Dadas cinco transações, Quando `rollback --prune --keep 2 --json`
  roda, Então lista três `delete` e duas `keep`, o total de bytes e `approval`
  (64 hex), avisa quando uma `delete` é a primeira transação da cadeia (a que
  guarda os dotfiles de antes do primeiro `apply`), com saída 0 e árvore de estado idêntica antes e depois (hash de
  todos os arquivos). `--keep` ausente, não inteiro ou menor que 1, `--keep`
  sem `--prune` e `--list` com `--prune` ou `--approve` saem com 2.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/history.bats::R-003 plano de poda não altera o estado e avisa sobre os originais; tests/history.bats::R-003 combinações inválidas de opções saem com 2; tests/history.bats::R-003 dry-run descarta a aprovação; tests/history.bats::R-003 sem transação atual o plano avisa que remove todas

### R-004 Seleção conservadora
- Enunciado: a poda mantém `latest` e os N-1 antecessores na cadeia e marca
  para remoção as demais transações, inclusive as fora da cadeia.
- Critério: Dada uma transação com status fora de `committed`, `rolled-back`
  e `failed-restored` (inclusive `pending` e `rolling-back`), um manifesto
  ausente ou ilegível, um nome que não seja 32 hex, um symlink, ou um item que
  não seja `manifest.json` ou backup numerado regular dentro de uma transação,
  Quando a poda é planejada, Então sai com 2, nada é marcado e a mensagem
  aponta o procedimento manual do SECURITY. `latest` nunca é marcada.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/history.bats::R-004 transação interrompida ou status desconhecido bloqueiam a poda; tests/history.bats::R-004 interrompida fora da cadeia não sugere rollback; tests/history.bats::R-004 entradas inválidas bloqueiam a poda sem alterar o estado; tests/test_boundaries.py::TransactionHistory.test_r004_pruning_never_follows_symlink_inside_transaction

### R-005 Poda aprovada
- Enunciado: com `--approve HASH`, a CLI replaneja sob o lock e remove só os
  diretórios do plano.
- Critério: Dado o hash do plano, Quando a poda roda, Então os diretórios
  `delete` deixam de existir, os `keep` e os demais arquivos de estado ficam
  byte a byte iguais, e a saída é 0. Com hash divergente ou estado alterado
  entre plano e execução, sai com 2 sem remover nada. Sob o lock, cada
  `delete`, da mais antiga para a mais nova, é renomeada para
  `devshell/pruning/ID` antes de ter o conteúdo removido, sem seguir symlinks.
  Dada uma falha injetada no meio, `transactions/` só contém transações
  inteiras, `rollback` e `apply` continuam funcionando, e a poda seguinte
  conclui a limpeza de `pruning/`.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/history.bats::R-005 poda aprovada remove só o plano e preserva o restante; tests/history.bats::R-005 aprovação vencida não remove nada; tests/test_boundaries.py::TransactionHistory.test_r005_interrupted_prune_leaves_only_whole_transactions

### R-006 Rollback após poda
- Enunciado: desfazer a transação mais antiga mantida não deixa `latest`
  apontando para uma transação podada.
- Critério: Dada uma poda com `--keep 1`, Quando `rollback --approve HASH`
  restaura a transação mantida, Então `latest` deixa de existir (o anterior só
  vira `latest` se tiver `manifest.json` legível), o próximo
  `rollback` responde "Nenhuma transação para restaurar." com saída 0, e
  `apply` seguinte funciona.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/history.bats::R-006 rollback da última transação mantida limpa latest e apply segue; tests/test_boundaries.py::TransactionHistory.test_r006_rollback_does_not_point_latest_to_unreadable_manifest

**CI agendado**

### R-010 Execução semanal completa
- Enunciado: o workflow `Verificações` roda toda semana com a mesma cobertura
  do disparo manual.
- Critério: Dado o workflow na `main`, Quando o evento `schedule` dispara
  (segunda 09:17 UTC), Então rodam `checks` com os cenários opcionais e a
  exigência de zero skips, os cinco `containers` e `online-smoke`. Verificação
  local: um teste lê `.github/workflows/ci.yml` como texto e confere o `cron` e
  que toda condição `workflow_dispatch` também aceita `schedule`. Verificação
  remota: a primeira execução agendada ou um disparo manual após o merge.
- Prioridade: média
- Estado: implementado
- Evidência: tests/test_ci_workflow.py::WeeklyWorkflow (local); a mesma cobertura passou por disparo manual no [workflow_dispatch 43185525822](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43185525822); a primeira execução agendada na `main` (segunda 2026-11-16, 09:17 UTC) segue pendente

**Lock das ferramentas uv**

### R-020 Lock com hash por ferramenta
- Enunciado: cada ferramenta de `manifests/python.json` tem
  `manifests/python-tools/NOME.txt` com todas as dependências fixadas por `==`
  e ao menos um `--hash=sha256:`, incluindo a própria ferramenta na versão do
  manifesto.
- Critério: Dado o perfil `science` e um arquivo ausente, um requisito sem
  `==`, sem hash sha256, ou a versão da ferramenta diferente da do manifesto,
  Quando `install --component python` planeja, Então sai com 2 e nada é
  instalado. O leitor junta continuações com `\`, ignora comentários e linhas
  vazias, e guarda o marcador de ambiente (`; ...`) sem avaliá-lo. Sem
  `python-tools` nos componentes, nenhum lock é exigido.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_boundaries.py::PythonToolLocks.test_r020_reads_continuations_comments_markers_and_normalizes_names; tests/test_boundaries.py::PythonToolLocks.test_r020_refuses_invalid_or_mismatched_locks; manifests/python-tools/ruff.txt; suíte completa sem skips, matriz e smoke online no [workflow_dispatch 43185525822](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43185525822) (T-900)

### R-021 Instalação com hash obrigatório
- Enunciado: `install --component python` cria, para cada ferramenta, uma venv
  própria em `$XDG_DATA_HOME/devshell/tools/NOME` com o CPython gerenciado de
  `tool_python`, instala o lock com `uv pip install --require-hashes --no-build
  -r LOCK` e liga `$UV_TOOL_BIN_DIR/NOME` à `bin/NOME` da venv por symlink.
  Os comandos apontam a venv por `--python`, rodam sem `VIRTUAL_ENV`,
  `CONDA_PREFIX` e variáveis `UV_*` do usuário além dos diretórios do Data Lab,
  e não baixam interpretador.
- Critério: Dado o plano, Quando é exibido, Então mostra os comandos `uv venv`
  e `uv pip install` com o lock e a flag `--require-hashes`, o diretório da
  venv e o symlink; o hash de aprovação muda quando o lock muda. Dada uma
  instalação aprovada num ambiente de teste, a ferramenta executa pelo symlink
  e repetir a instalação não altera nada; uma venv ativa de outro projeto sai
  intacta. Com `python-tools` nos componentes, `check()`, `setup` e `doctor`
  exigem o uv 0.13.5 ou superior.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/setup.bats::R-021 instalação preserva venv ativa de outro projeto e não chama uv tool; tests/setup.bats::R-021 repetir a instalação conforme não chama o uv para as ferramentas; tests/install.bats; fluxo com uv real no smoke online do [workflow_dispatch 43185525822](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43185525822) (T-900)

### R-022 Hash divergente ou dependência fora do lock recusados
- Enunciado: a instalação falha sem deixar ferramenta parcial quando um hash
  diverge ou uma dependência não está no lock.
- Critério: Dados dois wheels locais construídos no teste, A dependendo de B,
  servidos offline com `--find-links`, Quando o lock tem o hash de B errado, ou
  não tem B, Então `uv pip install --require-hashes` falha, a venv criada nesta
  execução é removida, nenhum symlink é criado e a saída é 2; com o lock
  correto, A executa pelo symlink. Verificação em dois níveis: o comportamento
  do uv com wheels reais offline (T-201) e o da CLI com uv simulado (T-205); o
  fluxo da CLI com uv real só roda com rede, no smoke (R-024).
- Prioridade: alta
- Estado: verificado
- Evidência: tests/uv_constraints.bats (uv real, offline); tests/test_boundaries.py::PythonToolLocks.test_r022_mode_fix_failure_removes_created_venv; tests/setup.bats::R-022 falha do uv pip install remove só a venv criada e sai com 2 (uv simulado); tests/setup.bats::R-022 falha na terceira ferramenta lista as concluídas e mantém as anteriores; suíte completa sem skips, matriz e smoke online no [workflow_dispatch 43185525822](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43185525822) (T-900)

### R-023 Doctor confere a ferramenta contra o lock
- Enunciado: `doctor` confere a venv, o interpretador, as distribuições
  instaladas e o symlink de cada ferramenta, sem executá-la.
- Critério: Dado um ambiente de ferramenta com uma distribuição em versão
  diferente do lock, uma distribuição ausente do lock, uma linha do lock sem
  marcador e sem distribuição instalada, um interpretador diferente de
  `tool_python`, ou um symlink que aponte para fora da venv, Quando
  `doctor --profile science` roda, Então há diagnóstico com o nome da
  ferramenta e saída 3. Nomes são comparados normalizados (PEP 503); linhas com
  marcador sem distribuição instalada não geram alerta. O hash do executável e
  dos módulos essenciais continua conferido pelo RECORD.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/setup.bats (oito testes R-023 do doctor, inclusive link para fora da venv e interpretador fora do CPython gerenciado); tests/test_boundaries.py::PythonToolLocks.test_r023_unsafe_managed_python_points_to_interpreter_not_venv e test_r023_unsafe_managed_python_is_manual_in_doctor (D-020); suíte completa sem skips, matriz e smoke online no [workflow_dispatch 43185525822](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43185525822) (T-900)

### R-024 Smoke online com lock
- Enunciado: o smoke online instala as ferramentas pelo fluxo com hash.
- Critério: Dado `scripts/online-smoke.sh` no CI, Quando roda, Então ruff,
  pre-commit e ipython instalam com `--require-hashes`, executam pelo symlink e
  a saída de `doctor --profile science` não aponta nenhuma ferramenta; o Ruff
  de `scripts/ci-setup.sh` também é instalado com o lock e `--require-hashes`.
- Prioridade: média
- Estado: verificado
- Evidência: scripts/online-smoke.sh no workflow_dispatch 42638571515 (sucesso); scripts/ci-setup.sh no job checks da mesma execução (sucesso)

### R-025 Migração explícita das instalações antigas
- Enunciado: a CLI não remove nem substitui instalações que não criou.
- Critério: Dado `$UV_TOOL_BIN_DIR/NOME` que não seja o symlink da venv do Data
  Lab (por exemplo o do `uv tool`), ou `devshell/tools/NOME` existente e
  divergente do lock, Quando `install --component python` planeja, Então sai
  com 2, nada é alterado e a mensagem traz o comando manual (`uv tool uninstall
  NOME`, ou revisar e mover o diretório). O mesmo bloqueio aparece em `setup
  --dry-run` e antes de qualquer comando administrativo do `setup`. Outras
  ferramentas do `uv tool` continuam intactas e a CLI não chama `uv tool`.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/setup.bats::R-025 instalação do uv tool bloqueia setup e install sem alterar nada; tests/setup.bats::R-025 dry-run mostra conflito do uv tool mesmo com reparo de permissão pendente; tests/setup.bats::R-025 setup science repara permissão de grupo antes de avaliar as ferramentas; tests/test_boundaries.py::PythonToolLocks.test_r025_states_absent_orphan_link_conflict_and_divergent; suíte completa sem skips, matriz e smoke online no [workflow_dispatch 43185525822](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43185525822) (T-900)

**Setup simplificado (Bloco D)**

Contexto: depois do Bloco C, atualizar a HOME exigiu `install --component
python` com hash copiado, `plan`/`apply` com a lista de perfis decorada e um
`chmod` manual. O `setup` já coordena os comandos com confirmações, mas não
lembra os perfis, pergunta por componente mesmo sem nada a fazer e não oferece
a correção dos modos das venvs. O caminho comum passa a ser `git pull` seguido
de `./bin/devshell setup`; os comandos individuais não mudam.

### R-040 Perfis lembrados
- Enunciado: depois de um `apply` concluído, a CLI guarda os perfis usados; um
  comando sem `--profile` usa os perfis guardados.
- Critério: Dado `apply --profile personal,science` concluído, Quando
  `setup`, `plan`, `doctor`, `diff`, `status` ou `install` rodam sem
  `--profile`, Então usam `personal,science`, e a saída mostra os perfis e a
  origem (`lembrados`, `informados` ou `padrão`). Com `--profile`, vale o
  informado, sem gravar nada até o próximo `apply`. Sem registro, vale
  `minimal`, exceto quando `~/.config/devshell/components` já tem componentes
  além dos de `minimal`: aí os comandos sem `--profile` saem com 2 pedindo
  `setup --profile ...` uma vez, para não rebaixar uma HOME já aplicada. Um
  `apply` sem arquivos a alterar também grava o registro. `plan`, `doctor`,
  `diff`, `status` e `--dry-run` não gravam o registro. `rollback` restaura os
  perfis guardados antes da transação. `project`, `install --component
  devshell` e `rollback` não dependem do registro; com `--profile` informado,
  um registro inválido só gera aviso.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/profiles.bats (14 testes R-040); tests/test_boundaries.py::RememberedProfiles (inclui test_r040_unsafe_record_refuses_apply_without_creating_transaction, test_r040_rollback_without_previous_profiles_ignores_unsafe_record e test_r040_apply_without_changes_replans_under_lock); suíte completa sem skips, matriz e smoke online no [workflow_dispatch 43185525822](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43185525822) (T-900)

### R-041 Resumo do setup antes da primeira confirmação
- Enunciado: o `setup` mostra, antes de qualquer pergunta, o que vai fazer.
- Critério: Dado um ambiente com reparos de permissão, pacotes nativos,
  componentes a instalar, ferramentas a migrar e dotfiles a atualizar, Quando
  `setup` roda, Então a primeira saída é um resumo com uma linha por etapa
  (quantidade e o que muda) e os bloqueios; com tudo em dia, o resumo diz
  "nada a fazer" e o setup termina com 0 sem perguntas. `setup --dry-run --json`
  traz o mesmo resumo num campo `summary`.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/setup.bats (três testes R-041 do resumo); suíte completa sem skips, matriz e smoke online no [workflow_dispatch 43185525822](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43185525822) (T-900)

### R-042 Componente sem nada a fazer não pede confirmação
- Enunciado: o `setup` só pergunta pelos componentes cujo plano prevê escrita.
- Critério: Dado um componente já instalado e conforme (binários e plugins com
  o mesmo hash do manifesto; Python com interpretadores presentes e ferramentas
  `conforme`), Quando `setup` roda, Então não há pergunta nem chamada de
  instalação para ele, e o resumo o lista como "em dia".
- Prioridade: média
- Estado: verificado
- Evidência: tests/setup.bats (testes R-042 de pending e da atualização do projeto); suíte completa sem skips, matriz e smoke online no [workflow_dispatch 43185525822](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43185525822) (T-900)

### R-043 Correção segura dos modos das venvs do Data Lab
- Enunciado: o `setup` oferece tirar a escrita de grupo e outros dos arquivos
  dentro de `devshell/tools/NOME`, com confirmação própria.
- Critério: Dada uma venv do Data Lab com arquivos 664 (cache do uv com umask
  002), Quando `setup` roda, Então o resumo e a revisão de permissões listam a
  correção, que só é aplicada depois do `s`, por descritor, sem seguir
  symlinks e conferindo a identidade de cada arquivo; depois dela o `doctor`
  não aponta a ferramenta. Fora de `devshell/tools`, nada muda. A remoção da
  escrita feita na instalação (Bloco C) também passa a ser por descritor.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/setup.bats (três testes R-043); tests/test_setup.py::PermissionReview.test_r043_venv_mode_items_ignore_symlinks_and_refuse_swaps; suíte completa sem skips, matriz e smoke online no [workflow_dispatch 43185525822](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43185525822) (T-900)

### R-044 Doctor indica o próximo passo
- Enunciado: com pendências, o `doctor` termina com o comando a rodar.
- Critério: Dado um `doctor` com pendências que o `setup` resolve (componente
  ausente, dotfile desatualizado, ferramenta ausente ou com modos inseguros),
  Quando roda, Então a última linha é "Próximo passo: ./bin/devshell setup" (com
  `--profile` só se os perfis não forem os lembrados) e o JSON traz
  `next_step` com `command` e `reason`; com pendência manual (conflito do `uv
  tool`, extensão Zsh insegura, arquivo `.zwc`), o próximo passo é a ação
  manual da mensagem; sem pendências, `next_step` é `null`.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_boundaries.py::DoctorNextStep (inclui test_r044_informed_profiles_equal_to_remembered_omit_profile); tests/setup.bats (dois testes R-044); suíte completa sem skips, matriz e smoke online no [workflow_dispatch 43185525822](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43185525822) (T-900)

### R-045 Documentação do caminho comum
- Enunciado: README e INSTALLATION abrem com o caminho comum de instalar e
  atualizar e mantêm os comandos individuais numa seção avançada.
- Critério: Dado o diff final, Quando revisado, Então "Atualizar" tem dois
  comandos (`git pull` e `./bin/devshell setup`), com saída de exemplo
  executada em HOME temporária, e a seção avançada mantém plan/apply/install/
  rollback com hash; CHANGELOG avisa da mudança do perfil padrão.
- Prioridade: média
- Estado: verificado
- Evidência: README.md (Atualizar); docs/INSTALLATION.md (Atualizar configuração e versões); CHANGELOG.md; revisão de documentação do T-900 (docs/VALIDATION.md)

### R-046 Perfis lembrados não encolhem a HOME aplicada
- Enunciado: um registro de perfis que não corresponde ao que está aplicado
  não pode tirar componentes em silêncio.
- Critério: Dado `~/.config/devshell/components` com componentes que os perfis
  lembrados não geram, Quando um comando roda sem `--profile`, Então sai com 2
  antes de qualquer plano, lista os componentes que sairiam e pede `setup
  --profile ...` uma vez, sem gravar nada. Com `--profile` informado, vale o
  informado. Perfis lembrados que só acrescentam componentes seguem normalmente.
- Prioridade: alta
- Estado: implementado
- Evidência: tests/profiles.bats (2 testes R-046)

**Estado preso à configuração (Bloco E0)**

Contexto: apuração do incidente do R-046 (ROADMAP, item 0). A cadeia de
transações da HOME afetada mostra o registro de perfis passando a `minimal`
entre a transação `49dd88de` (2026-11-09, criada antes do Bloco D, sem
`previous_profiles`) e a `c7209d5c` (2026-11-12, `previous_profiles:
minimal`), sem transação no meio. O único caminho que grava o registro sem
transação é o `apply` sem arquivos a alterar. O caso foi reproduzido numa HOME
simulada: com a HOME e o `XDG_STATE_HOME` reais, mas com `XDG_CONFIG_HOME`
apontando para um diretório que já correspondia a `minimal`, `plan` e
`apply` sem `--profile` caem no padrão `minimal` e no caminho sem mudanças, e
gravam `minimal` no registro real. No ambiente normal, esse registro tiraria os
mesmos 24 componentes do incidente. O estado não sabe a que configuração
pertence, e a mudança do registro não deixa rastro.

### R-047 Estado de outra configuração é recusado
- Enunciado: um comando não usa um estado que registra arquivos de outra HOME
  ou de outro `XDG_CONFIG_HOME`.
- Critério: Dado um `current.json` com alguma chave que é um alvo deste
  checkout sob outra raiz (o mesmo caminho relativo de
  `desired_files(all_components=True)`, mas sob outra HOME ou outro
  `XDG_CONFIG_HOME`), Quando qualquer comando roda com ou sem `--profile`,
  Então sai com 2 antes de qualquer plano, sem gravar nada. Isso vale também
  para `rollback`, `rollback --prune`, `update`, `setup` e `install`, inclusive
  `install --component devshell`, porque o recibo do lançador fica no mesmo
  estado. A checagem roda antes de `profiles-source` e antes do desvio de
  `project`/`rollback`/lançador em `bin/devshell`. Só ficam isentos `project`,
  que não usa o estado, e `rollback --list`, que só lê e serve para examinar o
  estado antes da saída manual. A recusa acontece também quando o registro
  mistura chaves da raiz atual e de outra. Uma chave fora do universo que não
  corresponde a nenhum alvo, como um dotfile removido do repositório, não
  bloqueia. A mensagem mostra o diretório de
  estado e a configuração a que ele pertence, e sugere rodar com o mesmo
  `XDG_CONFIG_HOME` e a mesma HOME, ou usar um `XDG_STATE_HOME` próprio. Um
  registro vazio ou ausente não bloqueia. Para mudar de vez o
  `XDG_CONFIG_HOME`, o caminho é manual e documentado: mover o diretório de
  estado antigo para fora (D-029). HOME ou XDG com `..` são recusados antes,
  pela mensagem de caminho inseguro, e não como "outra configuração".
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_boundaries.py::StateOwnership (reprodução do incidente, todos os comandos com e sem --profile, outra HOME, registro sem `components` e misto, ordem da mensagem, estados legítimos, isenções, `..`, `.local` 775 e dotfile antigo com nome de alvo); tests/profiles.bats::R-047; tests/transactions.bats (XDG relativo); suíte completa sem skips, matriz e smoke online no [workflow_dispatch 43229631375](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43229631375)

### R-048 Toda mudança do registro de perfis deixa transação
- Enunciado: o `apply` que muda os perfis registrados sem ter arquivos a
  alterar também cria uma transação.
- Critério: Dado um plano aprovado sem arquivos a alterar, com perfis
  diferentes dos registrados, Quando `apply --approve HASH` roda, Então é
  criada uma transação com os mesmos campos do caminho com escrita (`files:
  []`, `previous_registry`, `previous_latest`, `previous_profiles`, `created`,
  `status`), `latest` passa a apontar para ela e o registro é gravado dentro
  dela. `rollback --list` a mostra, e o `rollback` aprovado devolve os perfis
  anteriores, inclusive quando `previous_profiles` é `null` (remove o
  registro). A comparação usa a forma canônica dos perfis: um registro
  equivalente, mas escrito de outro jeito, não gera transação. Com perfis
  iguais, o `apply` sem mudanças não grava nada. A poda trata a transação como
  as outras; o aviso de "dotfiles de antes do primeiro apply" não aparece para
  uma transação sem arquivos.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_boundaries.py::RememberedProfiles.test_r048_* (transação sem arquivos, rollback com `null`, perfis iguais ou equivalentes, caminho de falha, poda, registro equivalente no plano); tests/setup.bats (R-040 "Registrar os perfis" abre transação); suíte completa sem skips no [workflow_dispatch 43229631375](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43229631375)

**Retirada de arquivos órfãos (Bloco E)**

Contexto: o registro `$XDG_STATE_HOME/devshell/current.json` só cresce. O
`apply` grava `registro anterior | arquivos escritos` e nunca tira uma
entrada. Quem troca `personal` por `minimal` fica com `nushell/config.nu`,
`nushell/env.nu`, `starship.toml` e `direnv/lib/devshell-python.sh` no disco e
no registro, sem aviso no `plan` nem no `doctor` (observado em 2026-11-12 numa
HOME temporária). Um dotfile removido ou renomeado no repositório também fica,
mas sai do universo: pela D-024 ele só deixa o registro (`forget-outside`) e a
remoção do arquivo é manual. É o item 1 do [ROADMAP](ROADMAP.md), com o escopo reduzido pela
D-022.

Termos: **órfão** é uma entrada do registro cujo caminho não está em
`desired_files()` dos perfis atuais. **Universo** é
`desired_files(all_components=True)`: todos os alvos que alguma combinação de
componentes deste checkout pode gerar, o mesmo conjunto que o rollback já usa
como escopo.

### R-050 Plano mostra os órfãos sem gravar
- Enunciado: `plan`, `status`, `diff` e `doctor` listam os órfãos e o que o
  próximo `apply` faria com cada um.
- Critério: Dado um registro com caminhos fora dos perfis atuais, Quando
  `plan` roda, Então cada órfão aparece com uma ação:
  - `remove`: está no universo, é arquivo regular do usuário com link único,
    em caminho seguro, e o SHA-256 atual é igual ao registrado;
  - `forget-edited`: o conteúdo atual difere do registrado (D-023);
  - `forget-missing`: o arquivo não existe mais;
  - `forget-outside`: fora do universo e sem corresponder a nenhum alvo, por
    exemplo dotfile removido do repositório (D-024). Chaves de outra HOME ou
    de outro `XDG_CONFIG_HOME` não chegam aqui: o R-047 recusa o comando
    antes;
  - `forget-unsafe`: no universo, mas inseguro: qualquer motivo de
    `path_issues` (symlink no caminho ou em ancestral, outro dono, permissões,
    caminho inválido), hardlink, tipo não regular ou `PermissionError` na
    leitura.

  A classificação segue esta ordem, e a primeira que vale decide:
  `forget-outside` → `forget-unsafe` → `forget-missing` → `forget-edited` →
  `remove`. O teste de universo compara o texto exato da chave com as chaves de
  `desired_files(all_components=True)` antes de qualquer `stat` ou leitura, de
  modo que um registro adulterado não faz a CLI tocar caminhos fora do
  universo. Nenhum caso lança exceção. A lista entra no hash de aprovação com
  caminho, ação, motivo e, nos `remove`, o snapshot completo; o JSON ganha o
  campo `retire`. O `diff` em texto mostra cada `remove` como diff unificado
  para vazio; conteúdo que não é UTF-8 aparece como "(conteúdo binário)".
  Nenhum desses comandos grava nada (AGENTS.md).
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_boundaries.py::OrphanRetirement (cinco ações, ordem, nenhum acesso ao disco fora do universo, sete casos inseguros, PermissionError, hash, comandos só de leitura, diff com placeholder binário); suíte completa sem skips no [workflow_dispatch 43235722293](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43235722293)

### R-051 Apply retira na mesma transação
- Enunciado: o `apply` aprovado remove os órfãos `remove` e tira do registro
  todos os órfãos, dentro da transação que já existe.
- Critério: Dado um plano aprovado com órfãos, Quando `apply --approve HASH`
  roda, Então, sob o lock, a CLI replaneja e confere o hash. Para cada
  `remove`, copia o arquivo para a transação e confere que o SHA-256 do backup
  é igual ao do `before`. Depois abre o diretório pai sem seguir symlinks,
  confere a identidade (`st_dev`, `st_ino`) do pai e do arquivo e o snapshot, e
  remove com `dir_fd`. A entrada vai para a lista do caminho de falha logo
  depois da remoção. O `current.json` final não tem nenhum órfão. Um plano só
  com órfãos, sem arquivos a escrever, também abre uma transação; só com
  `forget-*`, a transação tem `files: []`. Uma transação sem escrita não
  executa o Chezmoi. Se algo falha no meio, os arquivos já removidos voltam do
  backup e o registro anterior é restaurado, como numa escrita que falha. Diretórios que ficarem vazios não
  são removidos (D-025). Arquivos `forget-*` nunca são tocados.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_boundaries.py::OrphanRetirement.test_r051_* (backup e diretórios, plano só com órfãos sem Chezmoi, só forget, hash vencido, falha na segunda remoção, backup corrompido, pai trocado por symlink, arquivo trocado depois da conferência); suíte completa sem skips no [workflow_dispatch 43235722293](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43235722293)

### R-052 Rollback devolve o que foi retirado
- Enunciado: o `rollback` da transação recoloca os arquivos removidos e o
  registro anterior.
- Critério: Dado um `apply` que removeu órfãos, Quando `rollback` aprovado
  roda, Então cada arquivo volta com o conteúdo, o modo e o dono do backup, e
  `current.json` volta ao anterior, inclusive as entradas `forget-*`. Se o
  caminho de um arquivo removido foi recriado e editado depois do `apply`, o
  rollback recusa, como já faz com arquivo editado. Se o dotfile de um
  `remove` saiu do repositório depois do `apply`, o rollback recusa a
  transação (o caminho saiu do universo) com uma mensagem que aponta o backup
  em `transactions/ID` para a recuperação manual. O rollback de uma transação
  só com `forget-*` devolve as entradas ao registro. A poda (`rollback
  --prune`) trata essas transações como as outras e avisa quando remove a única
  cópia de um arquivo retirado.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_boundaries.py::OrphanRetirement.test_r052_* (rollback com conteúdo, modo e registro; caminho recriado e editado; dotfile que saiu do checkout; poda que avisa a única cópia; transação interrompida antes do backup); suíte completa sem skips no [workflow_dispatch 43235722293](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43235722293)

### R-053 Doctor e setup tratam órfãos como pendência do setup
- Enunciado: o `doctor` acusa os órfãos, e o `setup` os resolve na etapa de
  aplicação.
- Critério: Dado um registro com órfãos, Quando `doctor` roda, Então cada
  órfão gera um diagnóstico `arquivo gerenciado fora dos perfis: CAMINHO
  (AÇÃO)`, saída 3 e `next_step` `setup` (D-019). O resumo do `setup` conta os
  órfãos na etapa de aplicação e nunca a marca `em dia` com órfãos, nem só com
  `forget-*`. A etapa de aplicação considera os órfãos (R-042): um plano só com
  órfãos pergunta "Aplicar os dotfiles…", e a pergunta "Registrar os perfis…"
  nunca aparece nem aprova o hash quando `retire` não está vazio. A pergunta de
  confirmação diz quantos arquivos serão removidos e quantos só saem do
  registro. Quando há algum `remove`, o setup lista os arquivos e só segue se a
  pessoa digitar `retirar`, como já faz com `substituir` nos conflitos; outra
  resposta ou EOF cancela sem gravar nada. Motivo: no incidente do R-046, uma
  confirmação de diff comum bastou para tirar 24 componentes. Os órfãos do
  universo entram na revisão de permissões do setup (D-027). Depois do `setup`, o `doctor` não
  acusa mais órfãos.
- Prioridade: média
- Estado: verificado
- Evidência: tests/test_boundaries.py::OrphanRetirement.test_r053_* (doctor e next_step, resumo, revisão de permissões D-027, órfão sem reparo fora dela); tests/setup.bats (dois testes R-053: troca de perfil e plano só com órfãos, palavra retirar, sem "Registrar os perfis"); suíte completa sem skips no [workflow_dispatch 43235722293](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43235722293)

### R-055 Registro válido
- Enunciado: um `current.json` com formato inválido é recusado antes de
  qualquer classificação.
- Critério: Dado um `current.json` que não é objeto JSON, ou que tem chave que
  não é caminho absoluto em texto, ou valor que não é SHA-256 (64 hexadecimais
  minúsculos), Quando qualquer comando lê o registro, Então sai com 2 e uma
  mensagem que aponta o arquivo, sem traceback e sem gravar nada.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_boundaries.py::OrphanRetirement.test_r055_invalid_registry_is_refused; suíte completa sem skips no [workflow_dispatch 43235722293](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43235722293)

### R-054 Documentação da retirada
- Enunciado: README, USAGE, SECURITY e CHANGELOG explicam que trocar de perfil
  retira os arquivos que ficaram de fora, o que é preservado e como desfazer.
- Critério: Dado o diff final, Quando revisado, Então a USAGE tem um exemplo
  executado de troca de perfil com retirada, a tabela de recuperação do
  SECURITY inclui "arquivo retirado", com dois limites: o rollback recusa a
  transação se o dotfile saiu do repositório, e a poda pode remover a única
  cópia de um arquivo retirado. A SECURITY também lembra que, num perfil
  aplicado com `--replace-existing`, o original do usuário está só na
  transação daquele apply. A USAGE explica que um `XDG_CONFIG_HOME` diferente
  numa sessão é recusado pelo R-047, e não vira retirada. O CHANGELOG
  marca a mudança de comportamento do `apply`.
- Prioridade: média
- Estado: verificado
- Evidência: docs/USAGE.md (Trocar de perfil e retirar o que ficou de fora, com saída executada); docs/SECURITY.md (Retirada de arquivos fora dos perfis e linha da tabela de recuperação); docs/ARCHITECTURE.md; README.md; CHANGELOG.md

**Desinstalação de componentes (Bloco F)**

Contexto: item 2 do [ROADMAP](ROADMAP.md). O rollback desfaz só os dotfiles,
e não há caminho para retirar o que `install` colocou na HOME. A prova de que
um item é da CLI varia por componente:
- o lançador e o recibo dele (`devshell`) têm bytes exatos;
- as venvs das ferramentas (`python`) são conferidas contra o lock, e o
  symlink aponta para um caminho conhecido;
- o `pyinit` é um arquivo com o SHA-256 do manifesto;
- plugins e fonte saem de um pacote baixado, com hash só de alguns arquivos.

Escopo decidido pelo usuário em 2026-11-12: componentes com prova de dono, com
recibo novo para plugins, fonte e pyinit; desfazer é reinstalar; a saída
completa fica para depois (N-016).

### R-060 Plano de desinstalação sem gravar
- Enunciado: `uninstall --component X` mostra, sem gravar nada, o que seria
  removido e o que fica para remoção manual.
- Critério: Dado X em `python`, `devshell`, `plugins`, `firacode` ou
  `pyinit`, Quando `uninstall --component X` roda sem `--approve`, Então a
  saída lista cada caminho com a ação:
  - `remove`: a CLI prova que é dela (R-061);
  - `manual`: existe, mas não há prova, ou é inseguro (symlink, outro dono,
    hardlink, conteúdo diferente).

  O comando sai com 0, mostra o hash de aprovação e não grava nada; `--json`
  traz a lista. O plano só lê o cache (`CACHE/SHA256` já existente e
  conferido contra o manifesto): nunca baixa nem grava. Se X ainda está nos
  perfis lembrados (`python` corresponde a `python-tools`), o plano avisa que
  o próximo `setup` o reinstalaria. A lista de ferramentas vem do manifesto
  inteiro, sem depender dos perfis, e o comando não passa pela checagem do
  R-046. `uv`, `chezmoi`, `nu` e `starship` seguem o R-111. A checagem
  do R-047 vale também aqui. Restos de uma desinstalação interrompida em
  `DATA/devshell/uninstalling/` aparecem no plano e entram no hash; restos
  inesperados ali são `manual`.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_boundaries.py::Uninstall (componentes excluídos e desconhecidos, plano sem gravar, hash, aviso dos perfis lembrados e dos caminhos personalizados, restos em uninstalling/); tests/uninstall.bats; StateOwnership cobre o uninstall (R-047); suíte completa sem skips no [workflow_dispatch 43256501839](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43256501839)

### R-061 Só sai o que a CLI prova que é dela
- Enunciado: cada componente tem uma regra de prova, e sem ela nada é
  removido.
- Critério:
  - **`devshell`:** `~/.local/bin/devshell` e `STATE/launcher.json` iguais,
    byte a byte, ao que a CLI geraria para este checkout. Se o install usou
    `--replace-existing`, o original do usuário em `launcher-backups/ID/N`
    aparece como `manual`, com o comando de restauração; ele não é devolvido
    sozinho, porque pode estar desatualizado.
  - **`python`:** para cada ferramenta do manifesto, a venv em
    `devshell/tools/NOME` no estado `conforme` ou `sem-link` (D-012) **e** com
    inventário completo (D-033): cada arquivo da árvore está no RECORD de uma
    distribuição do lock, com o hash certo, ou numa lista fixa da venv. O
    digest do inventário entra no hash. Qualquer outro arquivo deixa a venv
    `manual`. Isso inclui um módulo editado, um `.pth`, um script em `bin/` e
    `share/` ou `etc/`. O symlink em `UV_TOOL_BIN_DIR/NOME` sai quando aponta
    para essa venv (`conforme` ou `link-orfao`). Com o link de outro dono, a
    venv conforme sai e o link fica `manual`. Venv `divergente` é `manual`,
    com a dica do reparo do setup quando o problema é só de modos. O CPython
    do uv nunca é removido. Se `UV_TOOL_BIN_DIR` ou `XDG_DATA_HOME` mudaram
    desde o install, o plano avisa que os caminhos antigos não são vistos.
  - **`pyinit`:** `~/.local/bin/pyinit` com o SHA-256 do manifesto atual ou
    com o SHA-256 gravado no recibo, que cobre uma versão anterior.
  - **`plugins` e `firacode`:** cada arquivo com o SHA-256 gravado no recibo
    do install (R-062), que vale mesmo depois de o manifesto mudar. Sem recibo,
    cada arquivo é comparado com o membro do pacote em cache (`CACHE/SHA256`,
    conferido pelo manifesto atual); uma instalação de versão anterior sem
    recibo é `manual`. Sem recibo e sem cache, o item é `manual`. Na pasta
    da fonte, só saem os arquivos com prova; fontes do usuário ficam.

  Diretórios seguem a D-034: só são removidos de baixo para cima, com
  `rmdir`, quando ficam vazios e estão dentro de `devshell/plugins/NOME`,
  `fonts/FiraCodeNerdFont` ou da venv.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_boundaries.py::Uninstall.test_r061_* (devshell, pyinit, plugins com recibo, cache ou nenhum, symlink e hardlink, inventário da venv e casos de borda, link que fica com a venv, resto sem prova, cache corrompido e recibo de outra versão); suíte completa sem skips no [workflow_dispatch 43256501839](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43256501839)

### R-062 Recibo de instalação para plugins, fonte e pyinit
- Enunciado: o `install` desses componentes grava o que escreveu.
- Critério: Dado um `install --component X` aprovado e concluído, Quando ele
  termina, Então `STATE/install-receipts/X.json` registra cada arquivo
  escrito ou conferido, com o SHA-256 e o SHA-256 do pacote de origem, e um
  campo `version`. Os caminhos são relativos ao destino do componente, sem
  `..`. O uninstall recusa um recibo que fuja disso e trata o componente como
  sem recibo. A gravação é atômica, sob o lock, depois de todas as escritas,
  e o arquivo é privado (0600). Um install sem mudança regrava o recibo se ele
  faltar, e um install que falha não grava recibo. A falta de recibo não torna
  o install `pending` nem é acusada pelo `doctor`. Um arquivo que já existia
  igual entra no recibo como "conferido": ao desinstalar ele sai, e ao
  reinstalar volta com os mesmos bytes e modo 0644. Instalações antigas só
  ganham recibo com um `install --approve` manual; o `setup` não o roda sem
  mudanças (R-042).
- Prioridade: média
- Estado: verificado
- Evidência: tests/test_boundaries.py::Uninstall.test_r062_* (recibo privado com todos os arquivos, regravado quando falta, ausente em install que falha e quando o fc-cache falha, recibo que foge do destino ignorado); suíte completa sem skips no [workflow_dispatch 43256501839](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43256501839)

### R-063 Remoção aprovada, sem backup
- Enunciado: com `--approve HASH`, a CLI remove os itens `remove` e nada
  mais.
- Critério: Dado o hash do plano, Quando `uninstall --component X --approve
  HASH` roda, Então, sob o lock, a CLI replaneja e confere o hash e remove
  cada item pelo descritor do diretório pai, sem seguir symlinks, conferindo
  identidade e conteúdo como na D-026. As venvs são renomeadas para
  `DATA/devshell/uninstalling/` (irmão de `tools/`, no mesmo sistema de
  arquivos), conferidas de novo contra o inventário e só então apagadas por
  um apagador recursivo por `dir_fd`, que não segue links. Se o inventário
  não bate depois de renomear, a venv volta ao lugar. O recibo do componente
  sai por último. Itens `manual` não são tocados. Para `firacode`, `fc-cache
  -f` roda depois, se existir. A saída diz que desfazer é `install
  --component X`. Uma interrupção deixa só itens inteiros, mais algum resto em
  `uninstalling/`, que o plano seguinte mostra e o apply aprovado limpa.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_boundaries.py::Uninstall.test_r063_* (plugins com diretórios de baixo para cima, arquivo do usuário que fica, hash vencido, falha no meio, fonte e fc-cache, lançador, venv por uninstalling/ mantendo o CPython, venv que volta ao lugar, limpeza de restos, rmtree sem proteção); tests/uninstall.bats; suíte completa sem skips no [workflow_dispatch 43256501839](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43256501839)

### R-064 Fora do setup e do rollback
- Enunciado: a desinstalação é sempre um comando explícito.
- Critério: O `setup` nunca chama `uninstall`; o `rollback` não desfaz uma
  desinstalação; `uninstall --dry-run` é igual ao plano. Não existe
  `--component all`, nem desinstalação de vários componentes num só hash.
- Prioridade: média
- Estado: verificado
- Evidência: bin/devshell (sem --component all, recusa de --profile e --replace-existing, --dry-run igual ao plano); tests/uninstall.bats; o setup e o rollback não chamam o uninstall (lib/setup.sh, lib/state.py)

### R-065 Documentação da desinstalação
- Enunciado: USAGE, SECURITY e CHANGELOG explicam o comando, o que fica e
  como desfazer.
- Critério: a USAGE traz um exemplo executado em HOME temporária; a tabela de
  recuperação do SECURITY ganha a linha "componente desinstalado"
  (reinstalar); a ajuda do `devshell` lista o comando; o CHANGELOG marca o
  comando novo e o recibo.
- Prioridade: média
- Estado: verificado
- Evidência: docs/USAGE.md (Desinstalar um componente, com saída executada); docs/SECURITY.md (seção e duas linhas na tabela de recuperação); docs/ARCHITECTURE.md; README.md; CHANGELOG.md; bin/devshell --help

**Saída completa (Bloco G)**

Contexto: item 2b do [ROADMAP](ROADMAP.md). Sair do Data Lab hoje exige rodar
`uninstall` por componente e repetir `rollback` uma vez por transação. Numa
HOME real são umas dezesseis transações, cada uma com o próprio hash. Escopo
decidido pelo usuário em 2026-11-12:
- um comando `leave`, por etapas, como o `setup`;
- se algum dotfile foi editado, nada é tocado;
- o estado da CLI fica por padrão;
- com `--purge-state`, o estado pode ser apagado por completo numa etapa
  final (R-074).

### R-070 Rollback da cadeia inteira num só plano
- Enunciado: `rollback --all` planeja, com um só hash, desfazer todas as
  transações da cadeia, da atual até a primeira.
- Critério:
  - **Plano, sem `--approve`:** sem gravar nada, lista as transações em ordem
    e, para cada arquivo, o que ele volta a ser: o original do backup ou
    removido. Também mostra os perfis que voltam.
  - **Conferência antes de qualquer gravação:** a cadeia inteira é simulada
    (D-035). Se algum arquivo foi editado depois do apply que o escreveu, ou
    se um backup falta ou não bate, o plano sai com 2, aponta o arquivo e a
    transação e não muda nada.
  - **Cadeia podada:** só conta como poda um `previous_latest` que não existe
    mais. Nesse caso o plano avisa que os originais anteriores não podem mais
    ser restaurados e lista o que continua gerenciado (o `previous_registry`
    da mais antiga) e os perfis que ficam lembrados.
  - **Cadeia inválida:** uma transação inválida ou ilegível na cadeia, um
    `previous_latest` presente e ilegível, ou `latest` ausente com
    transações `committed` fora da cadeia saem com 2. Nunca são tratados como
    "nada a fazer". A validação é uma só, a de `transaction_entry`.
  - **Estados:** `pending` ou `rolling-back` só são aceitos na transação do
    topo, com a mesma regra do `rollback_plan`. Em outra posição, saem com 2,
    assim como uma transação `rolled-back` ou `failed-restored` dentro da
    cadeia, cada caso com mensagem própria.
  - **Perfis desconhecidos:** um manifesto sem `previous_profiles` faz o
    plano dizer que os perfis que voltam são desconhecidos.
  - **Com `--approve HASH`:** sob um único lock, a CLI replaneja a cadeia,
    confere o hash e desfaz as transações uma a uma com a mesma rotina do
    `rollback` (D-038). Cada passo ainda confere a própria transação. Uma
    falha no meio deixa as já desfeitas como `rolled-back`, e o plano
    seguinte continua de onde parou. A saída é um relatório só, inclusive em
    `--json`.
  - **Modo alterado:** uma divergência só de modo, como um `chmod` depois do
    apply, bloqueia como edição, com a mensagem "modo alterado" e o `chmod`
    sugerido.
  - `--all` não se combina com `--list`, `--prune` ou `--keep`. Nem o plano
    nem `--dry-run` criam o diretório de estado ou o arquivo de lock.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_boundaries.py::ChainRollback (plano em ordem sem gravar, hash, aplicação que volta a HOME a antes da primeira transação, edição no meio, modo alterado, backup ausente, poda, cadeia inválida, latest ausente, pendurado ou malformado, ciclo, estados interrompidos, manifestos antigos, falha no meio com contagem, rollback simples inalterado); tests/leave.bats; suíte completa sem skips no [workflow_dispatch 43265525103](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43265525103)

### R-071 Comando `leave` por etapas
- Enunciado: `leave` coordena a saída: desinstala os componentes e desfaz a
  cadeia, com uma confirmação por etapa.
- Critério:
  - **Ordem:** o `leave` primeiro calcula todos os planos: o `rollback --all`
    e cada `uninstall`. Se qualquer um sai com erro (arquivo editado, backup
    ausente, caminho fora do checkout, R-047), o `leave` sai com 2 antes de
    qualquer pergunta e lista todos os bloqueios de uma vez.
  - **Entre etapas:** antes de cada etapa, o plano do `rollback --all` é
    recalculado (só leitura). Se ele passou a recusar, ou se uma etapa falha,
    o `leave` para e diz o que já foi feito e o comando para continuar. Uma
    etapa cujo plano recalculado não tem mais nada a fazer é pulada sem
    pergunta.
  - **Resumo:** mostra o que cada etapa fará — os `uninstall` de `python`,
    `plugins`, `firacode`, `pyinit` e `devshell`, nessa ordem, só os que têm
    algo a remover, e por último o `rollback --all`.
  - **Uma confirmação por etapa (`[s/N]`):** cada etapa mostra o próprio
    plano, pergunta e aplica com o próprio hash, recalculado na hora. Uma
    resposta nunca aprova outra etapa, e não há `--yes`.
  - **Cancelamento:** recusar uma etapa cancela as seguintes; as já feitas
    ficam.
  - **`--dry-run`:** só mostra o resumo, sem criar estado nem lock; com
    `--json`, o resumo vem em JSON.
  - **Perfis:** o `leave` não lê o registro de perfis para decidir, como o
    `rollback` e o `uninstall`, e recusa `--profile`, `--approve` e
    `--replace-existing`. O aviso do `uninstall` de que o próximo `setup`
    reinstalaria o componente é explicado no resumo: o `rollback --all`
    restaura os perfis de antes.
  - A checagem do R-047 vale também aqui.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_boundaries.py::LeaveHelpers (resumo em ordem, todos os bloqueios); tests/leave.bats (etapas com confirmação própria, arquivo editado antes da primeira pergunta, recusa no meio, --dry-run sem gravar, opções recusadas); suíte completa sem skips no [workflow_dispatch 43265525103](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43265525103)

### R-072 O que fica depois da saída
- Enunciado: o `leave` termina dizendo o que continua na máquina.
- Critério: a mensagem final lista:
  - o diretório de estado, com as transações e os backups;
  - o cache de artefatos;
  - os itens `manual` de cada `uninstall`;
  - os diretórios que a CLI criou e que ficaram (D-025), o `.zshenv.local` e
    o original do lançador em `launcher-backups`;
  - o `uv`, o `chezmoi` e o `nu`, se presentes;
  - o CPython do uv;
  - os pacotes do sistema.

  Para cada um, mostra o comando ou o caminho para remover à mão, usando
  `./bin/devshell`, porque o lançador já saiu. O SECURITY traz o caminho
  manual para um dotfile que saiu do checkout e bloqueia a cadeia. Sem
  `--purge-state`, o `leave` não apaga nada disso; com a opção, só o
  diretório de estado sai (R-074).
- Prioridade: média
- Estado: verificado
- Evidência: tests/test_boundaries.py::LeaveHelpers.test_r072_remains_lists_what_stays; tests/leave.bats (mensagem final); suíte completa sem skips no [workflow_dispatch 43265525103](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43265525103)

### R-074 Apagar o estado da CLI, por opção
- Enunciado: com `leave --purge-state`, a última etapa apaga o diretório de
  estado inteiro.
- Critério:
  - **Quando aparece:** só com a opção, e só depois de o `rollback --all` ter
    desfeito a cadeia inteira (sem `latest` e sem transação
    `pending`/`rolling-back`). Se algo ficou para trás, a etapa não é
    oferecida e a mensagem diz por quê.
  - **Plano:** mostra o diretório, o tamanho e o que ele contém
    (transações e backups, `launcher-backups`, `permission-repairs`,
    `install-receipts`, perfis, `current.json`). Avisa que é irreversível e
    que os backups somem.
  - **Confirmação:** a etapa só segue se a pessoa digitar `apagar`.
    Qualquer outra resposta ou EOF mantém tudo.
  - **Remoção:** sob o lock, o diretório é renomeado para um nome
    temporário ao lado dele e só então apagado, sem seguir symlinks. Se o
    diretório for symlink ou tiver ancestral inseguro, a etapa recusa.
  - **O que não sai:** o cache de artefatos e o CPython do uv; a mensagem
    final mostra como removê-los à mão.
  - **Sem a opção:** nada muda no estado, e `--purge-state` com `--dry-run`
    só mostra o plano.
- Prioridade: média
- Estado: verificado
- Evidência: tests/test_boundaries.py::LeaveHelpers.test_r074_* (oferecido só depois da cadeia inteira, recusado com transações fora da cadeia, remove só o estado, symlink e hash vencido, falha do rmtree, aviso do original do lançador); tests/leave.bats (palavra apagar); suíte completa sem skips no [workflow_dispatch 43265525103](https://github.com/talesgomes27/data-lab-dotfiles/actions/runs/43265525103)

### R-073 Documentação da saída
- Enunciado: README, USAGE, SECURITY e CHANGELOG explicam o `leave` e o
  `rollback --all`.
- Critério: a USAGE traz um exemplo executado em HOME temporária; a ajuda do
  `devshell` lista os dois; o SECURITY diz o que a saída restaura e o que não
  restaura (originais podados, arquivos editados).
- Prioridade: média
- Estado: verificado
- Evidência: docs/USAGE.md (Sair do Data Lab, com saída executada); docs/SECURITY.md (Saída completa e linha na tabela de recuperação); docs/ARCHITECTURE.md; README.md; CHANGELOG.md; bin/devshell --help

**Revisão assistida de manifestos (Bloco H)**

Contexto: item 3 do [ROADMAP](ROADMAP.md). Atualizar versões e checksums dos
manifestos é trabalho manual. A N-007 e o CONTRIBUTING proíbem que a CLI dos
usuários consulte versões novas. Escopo decidido pelo usuário em 2026-11-12:
- uma ferramenta de mantenedor, `scripts/review-manifests.py`, fora do
  `devshell`;
- relatório e patch gravados num diretório temporário;
- cada artefato novo é baixado e conferido;
- quatro grupos: binários do GitHub, plugins e fonte, ferramentas Python e
  CPython do uv.

O `pyinit` fica de fora: ele tem o fluxo próprio da skill `bump-pyinit`.

### R-080 Proposta sem tocar o repositório
- Enunciado: o script consulta as fontes oficiais e gera um relatório e um
  patch, sem gravar nada no checkout nem na HOME.
- Critério:
  - **Execução:** `python3 -I -B scripts/review-manifests.py` lê
    `manifests/artifacts.json`, `manifests/python.json` e
    `manifests/python-tools/`. Para cada item, diz se há versão nova e de onde
    ela veio.
  - **Patch:** com alguma proposta, grava em `--out DIR` (padrão: um
    diretório novo em `mktemp`) um `manifests.patch` aplicável com `git apply`
    e um `report.json`.
  - **O que não muda:** a árvore do repositório e a HOME ficam idênticas,
    comparadas por caminho, modo e SHA-256. Os downloads e o cache do uv vão
    para dentro de `--out`. Os comandos do `uv` rodam com `env -i` e com HOME,
    `XDG_*`, `UV_CACHE_DIR` e `UV_PYTHON_INSTALL_DIR` dentro de `--out`. O
    script define as variáveis de que `lib/` precisa apontando para `--out`
    antes de importá-la, e não usa o `download()` da CLI, que grava na HOME.
  - **Opções:** `--only GRUPO` (`github`, `plugins`, `python-tools`,
    `cpython`) limita a revisão; `--json` imprime o relatório.
  - **Saídas:**
    - 0, com ou sem proposta;
    - 2 em divergência de checksum, artefato inválido, host fora da lista, 404
      de uma combinação ou downgrade;
    - 2 também com um `--out` que já existe e não está vazio, com JSON
      inválido e com falha de TLS, que pode ser interceptação;
    - 3 sem rede, com o limite da API do GitHub esgotado (403 com
      `X-RateLimit-Remaining: 0`, com a mensagem da N-024), com 429 ou 5xx,
      ou sem o `uv` exigido.
    - A 2 tem precedência sobre a 3: um grupo indisponível nunca esconde um
      bloqueio de outro.
  - **Componente bloqueado:** um erro numa combinação bloqueia o componente
    inteiro, sem patch parcial com versões misturadas. Cada componente é
    revisado à parte, e o relatório lista todos. Com qualquer saída 2, não
    há patch nenhum; com só a 3, o patch traz o que foi conferido.
  - **Referências antigas:** o relatório lista, por busca no checkout, os
    arquivos que ainda citam as versões antigas (testes, fixtures, docs,
    exemplos, `ci-setup.sh`), para a pessoa revisar junto com o patch.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_review_manifests.py (R-080: isolamento, --only/--json, saída 2 com precedência sobre a 3 sem patch, --out não vazio recusado, bytecode, mapeamento HTTP, árvore inalterada); execução real em 2026-11-12 com o checkout inalterado (git status comparado) e patch aplicável com git apply --check

### R-081 Binários do GitHub, plugins e fonte
- Enunciado: para `uv`, `chezmoi`, `nu`, plugins e FiraCode, a versão nova vem
  da última release oficial, e o checksum é calculado do arquivo baixado.
- Critério:
  - **Versão:** a última release do repositório de origem do URL atual, que
    não seja pre-release nem draft. Para os plugins, sem release, vale a maior
    tag estável (`^v?\d+(\.\d+)+$`), ordenada por versão, e não pela ordem
    da API. A versão nova precisa ser maior que a atual; downgrade é recusado.
  - **Idade mínima:** uma release com menos de 7 dias entra no relatório como
    "aguardar" e fica sem patch, salvo com `--min-age-days 0`. O relatório
    traz o link das notas da release e a variação de tamanho de cada arquivo.
  - **URL e versão novas:** a troca preserva o formato de cada entrada (com ou
    sem o prefixo `v` no campo `version`) e é feita por regex nos segmentos do
    caminho do URL, nunca por `str.replace` no texto inteiro. O host precisa
    continuar `github.com` ou `api.github.com`.
  - **Redirecionamentos:** cada salto é validado, e não só o destino final. O
    salto precisa ser HTTPS, sem credenciais, e o host precisa estar em
    `github.com`, `api.github.com`, `objects.githubusercontent.com`,
    `release-assets.githubusercontent.com` ou `codeload.github.com`. A lista é
    conferida contra uma execução real no T-790.
  - **Download e checksum:** cada combinação de arquitetura e libc do
    manifesto é baixada para `--out`, com o limite de 256 MiB, e o SHA-256 é
    calculado.
  - **Conferência com o publicado:** quando a release publica checksums
    (`*.sha256`, `*checksums*.txt`, `SHA256SUMS`, `SHA-256.txt`) que citam o
    arquivo, eles precisam bater; se não batem, a saída é 2. Sem checksum
    publicado, o relatório diz isso de forma explícita em cada item, como nos
    plugins.
  - **Integridade não é auditoria:** um checksum que bate só prova o
    transporte. O relatório lembra de ler as notas da release, e os tarballs
    gerados pelo GitHub (plugins) não têm garantia de bytes estáveis.
  - **Conteúdo:** o conteúdo passa por `artifacts.members` (só essa função e
    `font_members` são reaproveitadas). O binário esperado tem de estar lá, e
    os arquivos de `health` (plugins e fonte) são recalculados. Nos binários,
    o cabeçalho ELF e o `e_machine` são conferidos contra a arquitetura da
    entrada, sem executar.
  - **Segurança:** nada baixado é executado nem extraído para o disco.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_review_manifests.py (R-081: quatro URLs e checksums, checksum publicado, combinação ausente, ELF de 64 bits, binário ausente, pre-release, downgrade, idade mínima, prefixo v, plugins, saltos de redirecionamento no Redirects real, download interrompido, JSON inválido, variação de tamanho); a lista de hosts não foi conferida com a rede real (403 do proxy da sessão)

### R-082 Ferramentas Python e locks
- Enunciado: para `ruff`, `pre-commit` e `ipython`, a versão nova vem do PyPI,
  e o lock é regenerado e conferido.
- Critério:
  - **Versão:** `info.version` de `https://pypi.org/pypi/NOME/json`.
  - **Lock:** com versão nova, o lock é regenerado em `--out` com o comando do
    CONTRIBUTING (`uv --no-config pip compile --universal --python-version
    MINOR --generate-hashes --index-url https://pypi.org/simple`), com HOME e
    cache temporários, `--no-build` e `--no-python-downloads`. O comando roda
    com `cwd` numa cópia de `manifests/python-tools/` e com o caminho
    relativo no `-o`, para o cabeçalho do lock sair igual ao do repositório.
    O resultado é validado com `python_tools.read_lock`.
  - **Plataformas:** o lock novo é conferido com `uv pip install --dry-run
    --no-build --require-hashes` nas quatro plataformas. Se alguma falhar, a
    ferramenta entra no relatório como bloqueada, sem patch.
  - **Patch:** troca a versão em `python.json` e o lock inteiro.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/test_review_manifests.py (R-082: argv do compile e do dry-run, env exato sem UV_* do usuário, falha numa plataforma); execução real: ruff 0.17.3 -> 0.17.4 com o lock regenerado e conferido nas quatro plataformas

### R-083 CPython do uv
- Enunciado: as versões de patch dos interpretadores são propostas a partir
  do que o `uv` instalado oferece.
- Critério:
  - **`uv` exigido:** a lista de patches vem embutida no binário do `uv`. Por
    isso, o `uv` no PATH precisa ter exatamente a versão fixada em
    `artifacts.json`, ou a versão nova que o próprio patch propõe para ele; se
    não, a saída é 3, com a versão esperada.
  - **Versão:** para cada minor de `interpreters`, o patch mais novo listado
    por `uv python list --all-versions --only-downloads --all-platforms
    --output-format json`, sem baixar nada. O filtro é `implementation`
    `cpython`, `variant` `default` e versão `^3\.\d+\.\d+$`, e o patch
    precisa existir nas quatro combinações de arquitetura e libc. O relatório
    mostra a versão do `uv` usada e diz se os pisos (`UV_HASH_FLOOR` e a
    versão mínima do `uv`) precisam subir para conhecer aquele patch.
  - **`tool_python`:** se ele muda, o patch o troca também. Como o minor
    continua o mesmo, os locks não mudam. O relatório avisa que todas as venvs
    instaladas passam a `divergente` (bloqueante), e que o CHANGELOG precisa
    de uma nota de migração.
- Prioridade: média
- Estado: verificado
- Evidência: tests/test_review_manifests.py (R-083: uv fixado exigido, filtro e quatro combinações, pisos UV_HASH_FLOOR no relatório); execução real: saída 3 com o uv 0.11.32 local diferente do fixado

### R-084 Validação e documentação
- Enunciado: o CONTRIBUTING descreve o fluxo, e o script é testado sem rede.
- Critério:
  - **Fluxo no CONTRIBUTING:** rodar o script, revisar o relatório e o patch,
    `git apply`, rodar `scripts/check.sh` e o `workflow_dispatch`, e auditar
    as notas da release. O script nunca roda no `check.sh` nem no CI.
  - **Testes:** com HTTP e `uv` simulados, os testes cobrem versão nova,
    nenhuma versão nova, divergência de checksum, host fora da lista,
    artefato sem o binário, lock que falha numa plataforma, CPython e a árvore
    inalterada. Cobrem também:
    - o chezmoi (dois formatos e tar.gz em aarch64) e o nu (versão duas vezes
      no URL);
    - redirecionamento intermediário em HTTP, limite da API, 404, pre-release,
      prefixo `v`, downgrade e idade mínima;
    - o argv e o env exatos do `uv`, o filtro do CPython e o cabeçalho ELF;
    - que o `bin/devshell` não expõe o script.
  - **CONTRIBUTING corrigido:** o comando de geração do lock passa a usar
    `--no-build` também no compile.
  - **CHANGELOG:** a ferramenta nova fica registrada na seção do mantenedor.
- Prioridade: média
- Estado: verificado
- Evidência: CONTRIBUTING.md (Revisão assistida de manifestos; --no-build no compile); CHANGELOG.md; docs/ARCHITECTURE.md; 26 testes sem rede em tests/test_review_manifests.py; o script não roda no check.sh nem no CI

**Documentação**

### R-030 Documentação fiel
- Enunciado: USAGE, SECURITY, ARCHITECTURE, CONTRIBUTING, CHANGELOG e
  VALIDATION descrevem os comandos, a irreversibilidade da poda, o
  agendamento e o lock, com os limites.
- Critério: Dado o diff final, Quando revisado, Então cada flag nova aparece em
  `devshell --help` e na USAGE com exemplo executado, a tabela de recuperação
  do SECURITY inclui a poda, CONTRIBUTING traz o comando de regeneração do lock
  e o ADR 004 registra D-007/D-008.
- Prioridade: média
- Estado: verificado
- Evidência: bin/devshell --help (--list, --prune --keep); docs/USAGE.md (rollback --list, --prune --keep, next_step), exemplos executados em HOME temporária sem criar estado; docs/SECURITY.md (Histórico e poda de backups, tabela de recuperação); CONTRIBUTING.md (regeneração do lock); docs/ADR/004-lock-ferramentas-uv.md (D-007, D-008)

**Atualização de ferramentas provada pelo recibo (E5)**

Contexto: item E5 do [parecer de auditoria](audit-report.md). Quando o
manifesto muda a versão de um artefato, o `install` recusava qualquer arquivo
preexistente diferente, e o INSTALLATION descrevia uma troca manual com backup.
Escopo decidido pelo usuário em 2026-12-08: todos os componentes de artefato
(uv, chezmoi, nu, plugins, firacode, pyinit), sem backup (D-043).

### R-090 Plano mostra a atualização
- Enunciado: com recibo válido cujos artefatos diferem dos do manifesto para
  esta arquitetura e libc, o plano de `install` traz `update_from` com os
  SHA-256 do recibo, e esse campo entra no hash de aprovação.
- Critério: Dado um recibo da versão anterior, Quando `install --component X`
  roda sem `--approve`, Então o JSON tem `update_from` e o texto avisa que só
  arquivos idênticos ao recibo serão trocados, sem backup; sem recibo ou com
  recibo em dia, o campo não aparece.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/setup.bats (R-091 install troca a versão anterior provada pelo recibo, sem backup)

### R-091 Troca só do que o recibo prova
- Enunciado: `install --approve` substitui um arquivo existente diferente do
  artefato novo somente se o SHA-256 atual for o registrado no recibo para
  aquele caminho; caso contrário, recusa com saída 2 e não altera nada. A troca
  é atômica, sob o lock, conferindo de novo cada alvo antes de gravar.
- Critério: Dado um arquivo instalado pela CLI e intocado, Quando a versão do
  manifesto muda e o install aprovado roda, Então o arquivo passa à versão nova
  com o modo do componente e o recibo passa a listar os artefatos novos. Dado o
  mesmo arquivo editado depois do install, Então a saída é 2, a mensagem cita o
  recibo e o conteúdo editado fica.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/setup.bats (R-091, dois cenários); tests/setup.bats (atualização manual preserva versão anterior e permite restaurar backup; fonte repete cache após falha sem regravar arquivos e recusa conflito)

### R-092 Recibo para todos os componentes de artefato
- Enunciado: uv, chezmoi e nu também gravam o recibo da R-062 depois de um
  install concluído. Instalações anteriores sem recibo seguem manuais até um
  `install --component X` na versão atual, que confere os bytes e grava o
  recibo.
- Critério: Dado `install --component chezmoi` aprovado, Então
  `STATE/install-receipts/chezmoi.json` existe com os artefatos do manifesto.
- Prioridade: média
- Estado: verificado
- Evidência: tests/setup.bats (R-091 install troca a versão anterior provada pelo recibo, sem backup)

### R-093 Setup oferece a atualização
- Enunciado: o `setup` inclui uv, chezmoi ou nu entre os componentes de usuário
  quando há atualização provada pelo recibo, mesmo com o comando no PATH, e não
  bloqueia pelo piso de versão quando o executável do PATH é o próprio
  `~/.local/bin/X` que será trocado. A troca tem a confirmação própria da etapa.
- Critério: Dado chezmoi instalado pelo setup e uma versão nova no manifesto,
  Quando `setup` roda, Então o resumo mostra `componente chezmoi: instalar ou
  atualizar`, a etapa pede confirmação, troca o executável, e um novo `setup`
  termina em "Nada a fazer".
- Prioridade: alta
- Estado: verificado
- Evidência: tests/setup.bats (R-093 setup oferece a atualização do chezmoi instalado pela CLI)

**Instalação sem Chezmoi e lançador no setup (S1, S3)**

Contexto: itens S1 e S3 do [parecer de auditoria](audit-report.md), pedidos
pelo usuário em 2026-12-08.

### R-101 Aplicar sem Chezmoi
- Enunciado: o perfil `minimal` não inclui `chezmoi`, e `apply` não executa
  nenhum Chezmoi; a guarda de fontes estáticas roda antes de gravar.
- Critério: Dado um `chezmoi` no PATH que falha, Quando `apply` aprovado roda,
  Então os dotfiles são gravados.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/transactions.bats (D-044 apply não executa o Chezmoi do PATH); tests/test_boundaries.py (fontes estáticas)

### R-102 Componente retirado não trava os perfis lembrados
- Enunciado: um nome no arquivo de componentes aplicado que não está em
  nenhum perfil de `profiles/` não conta para a R-046 nem para a recusa sem
  registro da R-040.
- Critério: Dada uma HOME com `bash zsh git uv chezmoi` aplicados e `minimal`
  lembrado, Quando `plan` roda sem `--profile`, Então sai com 0 e propõe
  regravar o arquivo de componentes; sem registro, a origem é `padrão`.
- Prioridade: alta
- Estado: verificado
- Evidência: tests/profiles.bats (D-044 componente que saiu de todos os perfis não trava os perfis lembrados)

### R-100 Lançador como etapa opcional do setup
- Enunciado: depois dos dotfiles e antes do `doctor`, o `setup` mostra o plano
  do lançador e pergunta se instala; recusar segue para o `doctor`. Um
  lançador diferente no destino só gera aviso. No resumo, a etapa
  `comando devshell (opcional)` aparece, mas não impede o "Nada a fazer".
- Critério: os três cenários de tests/setup.bats R-100 (instala com
  confirmação; recusa sem cancelar e sem voltar a perguntar quando o resto
  está em dia; lançador de outro checkout preservado).
- Prioridade: média
- Estado: verificado
- Evidência: tests/setup.bats (R-100, três cenários)

**Starship como componente de usuário**

Contexto: pedido do usuário em 2026-12-08: o Starship deve ser instalado pelo
projeto, como o uv, e não pelo pacote da distribuição.

### R-110 Starship da release oficial fixada
- Enunciado: `install --component starship` instala o binário da release
  oficial fixada em `manifests/artifacts.json`, por versão e SHA-256, em
  `~/.local/bin`, com recibo. O `setup` o trata como uv, chezmoi e nu: oferece
  quando falta no PATH ou quando o recibo mostra versão anterior, e nunca o pede
  ao gerenciador de pacotes.
- Critério: o plano para x86_64 e aarch64 aponta para o tarball musl da
  v1.27.0; com `personal` e sem starship no PATH, o dry-run lista `starship`
  em componentes de usuário e nenhum comando nativo, e o setup aprovado
  instala o binário e grava o recibo.
- Prioridade: média
- Estado: verificado
- Evidência: tests/install.bats (starship vem da release oficial fixada); tests/setup.bats (setup personal instala o starship do projeto, sem pacote da distribuição)

### R-111 Desinstalar uv, chezmoi, nu e starship com prova de dono
- Contexto: pedido do usuário em 2026-12-08. Com o recibo do install (R-090)
  e o pacote em cache, a CLI prova o que é dela; a recusa do N-014 vinha da
  falta dessa prova.
- Enunciado: `uninstall --component uv|chezmoi|nu|starship` planeja só os
  executáveis que o manifesto nomeia para o componente, mais os do recibo, em
  `~/.local/bin`; a pasta nunca é varrida. Remove o arquivo cujo SHA-256 é
  igual ao recibo ou ao pacote em cache conferido pelo manifesto; editado, ou
  sem recibo e sem cache, fica `manual`. O plano nunca baixa. Depois de
  aprovar, remove também o recibo. Para o `uv`, avisa que ele está no perfil
  `minimal` (o próximo `setup` o reinstala) e que ferramentas Python, `pyinit`
  e `project` dependem dele; venvs e CPython ficam (N-015). A saída (`leave`)
  continua sem desinstalá-los (N-019).
- Critério: com recibo ou cache, o plano lista `remove` só para esses nomes e
  nunca para outro arquivo de `~/.local/bin`; sem prova, `manual`; sem nada
  instalado, plano vazio e HOME intacta; o apply remove o binário e o recibo.
- Prioridade: média
- Estado: verificado
- Evidência: tests/test_boundaries.py (test_r111_*); tests/uninstall.bats (R-111)

### R-112 Python da CLI por `DEVSHELL_PYTHON`
- Contexto: auditoria de 2026-12-08. Ubuntu 22.04 (3.10) e RHEL 9 (3.9) têm
  `/usr/bin/python3` anterior a 3.11, mas oferecem `python3.11` como pacote.
- Enunciado: sem `DEVSHELL_PYTHON`, a CLI usa `/usr/bin/python3 -I -B`. Com
  ele, usa esse caminho, também com `-I -B`, só se for absoluto, existir como
  executável regular e o arquivo, o diretório do caminho dado e o do destino
  real forem de root ou do usuário, sem escrita de grupo/outros; senão sai com
  3 antes de executá-lo. Python ausente ou anterior a 3.11 sai com 3 e indica
  o pacote `python3.11` e `DEVSHELL_PYTHON`. Os helpers das shells continuam
  em `/usr/bin/python3`, que funciona a partir de 3.9.
- Critério: um `DEVSHELL_PYTHON` confiável é o que executa; relativo, ausente
  ou gravável por outros é recusado sem execução; versão antiga recebe a
  alternativa.
- Prioridade: média
- Estado: verificado
- Evidência: tests/devshell_python.bats (R-112)

## Fora do escopo

### N-001 Poda de `launcher-backups`, `permission-repairs`, `manual-backups` e `user-config-backups`
### N-002 Poda automática ou por idade, sem aprovação
### N-003 Reinstalação automática, `--force` ou remoção pela CLI de ferramentas fora do lock ou instaladas pelo `uv tool`
### N-004 Lock do próprio uv, do Chezmoi ou do Nushell (já fixados por SHA-256 em `artifacts.json`)
### N-005 Revisão assistida de manifestos, Quarto, desinstalação e Git gerenciado (itens 5 a 9 da conversa); a desinstalação passou ao Bloco F
### N-006 Alerta por canal além da notificação padrão do GitHub
### N-007 `git pull`, atualização do checkout ou verificação de versões nova pela CLI
### N-008 `--yes` ou aprovação automática no setup
### N-009 Migrações declarativas, desinstalação e mudança da D-013 (itens 4 a 6 da proposta); a desinstalação passou ao Bloco F

### N-010 Manifesto de migrações declarativas (`manifests/migrations.json`): sem caso que o registro não cubra (D-022)
### N-011 Migração automática das instalações pelo `uv tool` (a D-013 continua manual)
### N-012 No Bloco E, remoção de diretórios vazios, do launcher, das ferramentas, dos plugins ou da fonte (o Bloco F trata dos componentes, com a regra de diretórios da D-034)
### N-013 Remoção de arquivo fora do universo ou editado, mesmo com `--replace-existing`

### N-014 Desinstalar `uv`, `chezmoi` ou `nu` sem prova de dono (substituído pelo R-111 em 2026-12-08)
### N-015 Remover o CPython do uv, pacotes do sistema ou ambientes de projeto
### N-016 Saída completa (desinstalar tudo e voltar os dotfiles ao estado anterior ao Data Lab): item próprio no ROADMAP
### N-017 Backup do que é desinstalado; desfazer é reinstalar

### N-018 Apagar o cache de artefatos, ou apagar o estado sem `--purge-state` ou antes de desfazer a cadeia inteira
### N-019 Desinstalar `uv`, `chezmoi`, `nu`, o CPython do uv ou pacotes do sistema na saída
### N-020 Restaurar originais de transações já podadas

### N-021 Comando do `devshell` que consulte versões novas (a N-007 continua valendo para a CLI dos usuários)
### N-022 Aplicar o patch, fazer commit ou abrir PR pelo script
### N-023 Atualizar o `pyinit` (fluxo da skill `bump-pyinit`) ou os pacotes da distribuição (`packages.tsv` não fixa versões)
### N-024 Token do GitHub ou qualquer segredo: o script usa a API pública, e o limite de requisições é dito na mensagem

## Decisões

### D-001 Flags no comando `rollback`
`--list` e `--prune --keep N` ficam em `rollback`, que já é dono do journal.
`bin/devshell` aceita `--list`, `--prune` e `--keep` só em `rollback`. Evita
um subcomando novo e reaproveita `latest_transaction`, `locked` e `safe_path`
de `lib/state.py`.

### D-002 `--keep` obrigatório
Sem valor padrão: a quantidade a manter é escolha explícita, porque a poda é
irreversível. `latest` é sempre mantida, então `--keep 1` é o mínimo.

### D-003 Hash de aprovação da poda
O hash cobre o conteúdo de `latest`, o valor de N e, para cada transação, id,
status, decisão (`keep`/`delete`) e o SHA-256 e tamanho de cada arquivo. Qualquer mudança entre plano e
execução invalida a aprovação, como em `apply` e `rollback`.

### D-004 Rollback na borda do histórico
Em `rollback`, `latest` só passa a `previous_latest` se essa transação tiver
`manifest.json` legível; senão `latest` é removido. Não reescreve manifestos (o journal não é editado).

### D-009 Poda por renomeação
Cada transação a remover sai primeiro de `transactions/` por `os.rename` para
`devshell/pruning/ID`, no mesmo sistema de arquivos, e só então tem o conteúdo
apagado com `dir_fd` e `O_NOFOLLOW`. Uma interrupção deixa resto apenas em
`pruning/`, que nenhum leitor do journal consulta e que a poda seguinte limpa.

### D-010 Piso do uv acompanha a prova
Com `python-tools` nos componentes, `check()` e `VERSION_FLOORS` (usado por
`setup` e `doctor`) exigem o uv na versão em que Q-001 e R-022 foram provados
(0.13.5), porque a verificação de hash depende dele.

### D-005 `created` opcional
Novos manifestos ganham `created`; leitores tratam ausência como `null`. O
campo não entra no hash do plano de `apply`.

### D-006 Cron semanal fora da hora cheia
`17 9 * * 1` (segunda, 09:17 UTC, 06:17 em Brasília), longe do início da hora,
quando o GitHub atrasa ou descarta execuções. As condições dos jobs passam a
`github.event_name == 'workflow_dispatch' || github.event_name == 'schedule'`.

### D-007 Um lock com hash por ferramenta
Gerado na revisão de manifesto com `uv --no-config pip compile --universal
--python-version 3.13 --generate-hashes --index-url https://pypi.org/simple
--no-python-downloads` a partir de `NOME==VERSÃO`, e versionado em
`manifests/python-tools/`. `--python-version` é o `tool_python` de
`manifests/python.json` em minor. Um arquivo por ferramenta evita conflito de
dependências entre elas.

### D-008 Venv própria com `uv pip install --require-hashes` (adotada)
O `uv tool install` não aplica hashes (Q-001). Cada ferramenta vira uma venv
criada por `uv venv --managed-python --python TOOL_PYTHON` e preenchida por
`uv pip install --require-hashes --no-build -r LOCK`. `install -r` foi
escolhido sobre `sync` porque recusa dependência ausente do lock. O destino
é sempre `--python VENV/bin/python`, com `--link-mode copy` para a venv não ter
hardlinks no cache do uv, `--no-python-downloads` e `--offline` no modo
offline. A venv é dedicada; distribuições extras aparecem no doctor.

### D-011 Local e executáveis
As venvs ficam em `$XDG_DATA_HOME/devshell/tools/NOME`, fora do registro do
`uv tool`. O executável é um symlink em `$UV_TOOL_BIN_DIR` (o mesmo diretório
que as shells já põem no PATH) para `bin/NOME` da venv, como o `uv tool` faz.

### D-012 Falha não deixa ferramenta parcial
A instalação roda num helper Python sob `fs.locked()`, que reclassifica cada
ferramenta (ausente, conforme, divergente) antes de criar algo. A venv nasce no
destino final, porque o uv grava o caminho nos executáveis: o diretório é
criado com `os.mkdir` exclusivo, o que marca que a CLI o criou nesta execução,
e só então o `uv venv` roda nele. Se o `uv pip install` falhar, a CLI remove
essa venv com `shutil.rmtree` (que no Linux não segue symlinks), não cria o
symlink e sai com 2; as ferramentas anteriores do mesmo plano ficam e o
relatório diz quais. O symlink é criado com `os.symlink`, que falha se algo
já existe. Uma interrupção por sinal deixa uma venv parcial, que a execução
seguinte trata como divergente e bloqueia para revisão manual.

### D-013 Migração manual
Instalações anteriores feitas pelo `uv tool` bloqueiam o plano com o comando
`uv tool uninstall NOME`. A CLI não chama `uv tool`, para não afetar outras
ferramentas do usuário. O ADR 003 passa a apontar o ADR 004 para as CLI Python.

### D-014 Perfis em arquivo de estado próprio
Os perfis ficam em `$XDG_STATE_HOME/devshell/profiles`, numa forma canônica
(sem duplicatas, sem o `minimal` implícito, na ordem informada), validada
como em `resolve_profiles`. Não vão para `~/.config/devshell/components`, que
o Nushell lê inteiro. Num `apply` com arquivos a alterar, o registro é gravado
na transação, depois de `current.json`, e o manifesto guarda
`previous_profiles` (texto ou `null`); o caminho de falha e o `rollback` o
restauram (`null` remove o registro; manifesto antigo sem a chave deixa o
registro como está e o rollback avisa "perfis anteriores desconhecidos; informe
--profile"). Num `apply` sem arquivos a alterar e sem órfãos (Bloco E), o registro só é
gravado se os perfis mudarem, e então numa transação com `files: []` (R-048,
D-028). O registro nunca é um item de
`transactions/ID`, o que preserva a poda e o `--list` do Bloco A.

### D-015 Precedência: informado, lembrado, `minimal`
Vale para `setup`, `plan`, `apply`, `update`, `diff`, `status`, `doctor` e
`install` (menos `--component devshell`). `project`, `install --component
devshell` e `rollback` não leem o registro; a guarda de `project` passa a
olhar se `--profile` foi informado. A leitura é feita por um helper Python de
`state.py`, com o mesmo `xdg()` da gravação e sem `mkdir`; ela confere o próprio
arquivo (regular, do usuário, sem symlink nem hardlink) mas não os ancestrais,
para um `~/.local` com escrita de grupo não impedir o `setup` de oferecer o
reparo. A gravação continua com `safe_path`.

Revisão na execução (2026-11-09): a ordem informada é mantida, em vez da ordem
de `profiles/`, porque reordenar mudaria a ordem dos componentes e reescreveria
`~/.config/devshell/components` de quem já aplicou; `personal,science` e
`science,personal` são seleções distintas no hash. Num `apply` sem arquivos a
alterar pelo `setup`, o registro dos perfis tem confirmação própria. Sem
`--profile`, um registro inválido sai com 2 e a mensagem pede `--profile`;
com `--profile`, vira aviso. A origem (`lembrados`, `informados` ou
`padrão`) vai em `profile_source`, fora do hash de aprovação, como `created`.
Sem registro e com `components` além de `minimal`, a origem é `desconhecida`
e os comandos sem `--profile` saem com 2 (R-040).

### D-016 Resumo como previsão das inspeções existentes
O resumo de R-041 vem de `setup inspect` e dos planos de `install` e `plan`,
sem estado novo e sem rede. Etapas que dependem do reparo de permissões
(Python, versões) aparecem como "reavaliado depois do reparo". Cada etapa
recalcula o próprio plano antes da sua pergunta; não há confirmação global, e o
resumo diz que cada etapa pede a sua.

### D-017 `pending` por componente
`pending` entra no plano de `install`, fora do hash de aprovação. Por
componente: `pyinit`, hash do destino e bit de execução; `plugins` e
`firacode`, os checksums `health` de `artifacts.json` (a mesma conferência do
doctor, um subconjunto dos arquivos, registrado como limite); `uv`, `chezmoi` e
`nu`, que já ficam fora de `user_components` quando presentes; `python`,
interpretadores do manifesto presentes em `UV_PYTHON_INSTALL_DIR` e todas as
ferramentas `conforme`. O `setup` só pergunta quando `pending` é verdadeiro.

### D-018 Modos das venvs na revisão de permissões do setup
A revisão ganha uma categoria própria: arquivos regulares e diretórios com
escrita de grupo ou outros dentro de `devshell/tools/NOME` com `pyvenv.cfg`
regular, obtidos por `os.walk` sem seguir symlinks; symlinks da venv são
ignorados, não recusados, e os itens não passam pelas checagens de hardlink e
dono de `target_paths`. O texto agrupa por venv (quantidade e exemplos) e o JSON
mantém a identidade de cada item. O reparo usa `repair_permission`, que abre
com `O_NOFOLLOW` no último componente e confere a identidade antes do `fchmod`;
a instalação passa a usar uma função equivalente em `state.py`, sem importar
`setup` (evita ciclo). A mensagem do doctor para esse caso é própria ("modos
inseguros na venv; o setup corrige"), distinta de uma venv divergente.

### D-019 Regras do próximo passo
Um `next_step` só: se houver pendência manual, a primeira delas; senão, se
houver pendência que o `setup` resolve, o `setup` (com `--profile` só quando a
origem não é `lembrados`); senão, `null`. Um doctor que sai com 2 não emite
`next_step`. Invariante testada: depois de um `setup` que diz "nada a fazer",
o doctor nunca sugere `setup`. A classificação é uma tabela de padrões das
mensagens, com teste por tipo; ficam como ação manual, por escolha, a
integridade divergente de um componente e o interpretador uv divergente (a
reinstalação não remove o que diverge), `permissões inseguras` fora das venvs
(o reparo do setup não cobre todo caminho que o doctor confere) e o componente
que está em `~/.local/bin` fora do PATH da sessão (abrir uma shell nova
resolve). O doctor deixou de acusar `arquivo gerenciado divergente` quando o
arquivo já é igual ao desejado e só o registro em `current.json` difere: o
apply seguinte reescreve o registro, e acusar levaria a um setup sem nada a
fazer; `next_step` entra no CHANGELOG como campo novo
do JSON.

### D-020 CPython gerenciado inseguro é ação manual sobre o interpretador
Interpretador e `patchlevel.h` ficam em `UV_PYTHON_INSTALL_DIR`, fora da venv.
Se um deles, ou um ancestral, tem caminho inseguro (escrita de grupo/outros,
dono inesperado, symlink), a ferramenta continua `divergente` e bloqueante,
mas a mensagem aponta o diretório do CPython e, para modos, `chmod -R go-w`
nele, sem pedir para mover a venv. No doctor, o interpretador aparece como
`interpretador uv com caminho inseguro`, ação manual. O setup não corrige esses
modos: o diretório é do uv e pode servir outros projetos, fora do escopo
restrito das escritas. Achado P2 da revisão do T-900.

### D-021 Registro de perfis conferido contra os componentes aplicados
Em 2026-11-12, uma HOME aplicada com `personal,science,extras` tinha o registro
`minimal`, e o `setup` propôs, como um diff comum, tirar 24 componentes de
`components`; a mudança foi aplicada. A origem do registro não foi apurada: não
há transação entre 2026-11-09 e 2026-11-12 que o explique. Depois de
`resolve_profiles`, quando a origem é `lembrados`, `state.py profiles-check`
compara o `components` aplicado com os componentes dos perfis lembrados e sai
com 2 se algum sairia. Só a remoção bloqueia: uma versão nova que acrescenta
componente a um perfil segue o caminho comum. Uma versão que tira componente
de um perfil também passa a pedir `--profile` uma vez; é o custo aceito, porque
encolher a HOME precisa ser uma escolha explícita.

```mermaid
flowchart LR
  M[manifests/python.json] --> P[install --component python: plano]
  L[manifests/python-tools/NOME.txt] --> P
  P --> H[hash aprovado]
  H --> V[uv venv devshell/tools/NOME com tool_python]
  V --> U[uv pip install --require-hashes --no-build -r L]
  U --> E[symlink em UV_TOOL_BIN_DIR]
  E --> D[doctor: venv, interpretador, dist-info x lock, RECORD]
  S[(transactions/ID)] --> LI[rollback --list]
  S --> PR[rollback --prune --keep N]
  PR --> H2[hash aprovado + lock]
  H2 --> X[remove só os ids do plano]
```

### D-022 O registro é a fonte da retirada, sem manifesto de migrações
O registro já diz o que a CLI escreveu e com que conteúdo. Arquivo renomeado no
repositório equivale a "o antigo fica órfão e o novo é escrito". No histórico
do repositório não houve migração de dotfile que precisasse de mais do que
isso. A única migração real, a D-013, mexe num ambiente externo sem desfazer e
continua manual. Um manifesto (N-010) só entra quando houver um caso concreto.
Decidido pelo usuário em 2026-11-12.

### D-023 Órfão editado é preservado e sai do registro
Se o SHA-256 atual difere do registrado, o conteúdo é do usuário: o arquivo
fica intacto, a entrada sai do registro e o plano avisa. Não há flag para
removê-lo (N-013). Decidido pelo usuário em 2026-11-12.

### D-024 Só o universo pode ser removido
Remover só caminhos de `desired_files(all_components=True)` mantém a retirada
dentro do escopo que o rollback já aceita (`rollback_plan` recusa caminhos fora
dele). Um registro adulterado não consegue apontar a remoção para fora dos
alvos que o checkout pode gerar. O que está fora, como um dotfile removido do
repositório, é preservado e sai do registro com aviso para remoção manual. Um
`XDG_CONFIG_HOME` antigo não chega à classificação, porque o R-047 recusa o
comando antes.

### D-025 Diretórios ficam
Diretórios vazios depois da retirada não são removidos, como já diz a tabela de
recuperação do SECURITY ("diretórios criados podem permanecer vazios").
Remover diretórios exigiria saber quais a CLI criou, o que o journal não
registra.

### D-026 Formato no journal
Cada `remove` entra em `files` do manifesto da transação com `action:
remove`, `before` (snapshot), `after: null`, `backup` e, depois da remoção,
`applied: null`. Assim `restore_entry` e `rollback_plan` funcionam sem mudança
de formato. As entradas `forget-*` vão para um campo `forgotten`, só para
relatório; o registro anterior já fica em `previous_registry`. Manifestos
antigos, sem esses campos, continuam aceitos.

### D-027 Órfãos do universo na revisão de permissões do setup
Um ancestral com escrita de grupo transformaria o órfão em `forget-unsafe`, e a
entrada sairia do registro sem que o arquivo pudesse ser removido depois.
Para evitar isso, `target_paths` inclui os órfãos que estão no universo. O
setup oferece o reparo antes da etapa de aplicação, e o plano é recalculado
depois. Fora do setup, `forget-unsafe` é definitivo: a entrada sai do registro
e o arquivo fica para remoção manual. Achado P2 da revisão do plano.

### D-028 Transação sem arquivos para a mudança de perfis
A transação leve reaproveita o journal, o `rollback`, o `--list` e a poda sem
formato novo: `files: []` já é aceito por `rollback_plan` (nenhuma entrada a
conferir), e `previous_profiles` já é restaurado. Uma alternativa seria um log
só de perfis, mas teria leitura, poda e rollback próprios. Substitui o "sem
transação" da D-014.

### D-029 Todas as chaves do registro contra o universo, e saída manual
O universo é decomposto em pares (raiz, caminho relativo): HOME para
`.zshenv` e `.bash_aliases`, e `XDG_CONFIG_HOME` para o resto. Uma chave do
registro pertence a outra configuração quando termina em `/` + um desses
caminhos relativos e o prefixo é diferente da raiz atual. A comparação é feita
no texto exato da chave, sem `stat` nem leitura. Um prefixo dentro da
configuração atual não conta como outra raiz: é um arquivo antigo que termina
com o nome de um alvo, como `CONFIG/ferramenta-antiga/starship.toml`. O
`current.json` é lido conferindo só o próprio arquivo (`read_own_regular`).
Ancestrais com escrita de grupo continuam sendo assunto da revisão de
permissões do setup (D-015) e não bloqueiam antes dela. Achado P1 da revisão
do código. Usar todas as chaves, e não
só algumas âncoras, cobre registros em que um alvo nunca entrou (porque
estava igual no primeiro apply) e registros que misturam duas configurações.
Não muda o formato do estado e vale para estados criados antes deste bloco.
Não há flag para contornar (como a N-008).

Para mudar de vez a configuração, a pessoa move o diretório de estado antigo
para fora e roda `setup --profile` na nova. O estado antigo leva junto as
transações, o recibo do lançador, `permission-repairs` e o registro de perfis.
Para consultá-lo ou fazer rollback dele, basta rodar com `XDG_STATE_HOME`
apontando para o diretório pai dele e com o `XDG_CONFIG_HOME` antigo. Como a
recusa vem antes de qualquer plano, o Bloco E nunca classifica chaves de outra
configuração: `forget-outside` fica restrito a chaves que não correspondem a
nenhum alvo.

### D-030 Prova de dono por componente, sem registro global
Cada componente já tem, ou passa a ter, uma prova local: bytes exatos
(`devshell`, `pyinit`), conferência contra o lock (`python`) ou recibo
(`plugins`, `firacode`). Um registro global de instalações exigiria migrar
todas as HOMEs; a prova por componente vale também para instalações antigas,
com o pacote em cache como alternativa ao recibo.

### D-031 Desfazer é reinstalar, sem backup
Só sai o que é idêntico ao manifesto, ao lock ou ao recibo, então reinstalar
devolve exatamente os mesmos bytes. Copiar venvs e fontes para backups
ocuparia disco e complicaria a poda, sem proteger nada que a reinstalação não
proteja. Decidido pelo usuário em 2026-11-12.

### D-032 Recibo em `STATE/install-receipts`
Um JSON por componente: `{"version": 1, "component": X, "destination":
CAMINHO, "files": {RELATIVO: SHA-256}, "artifacts": [SHA-256]}`. Fica no
estado, não em `transactions/`: não entra na poda nem no rollback, e só o
`uninstall` o remove.

### D-033 Inventário completo da venv
O estado `conforme` (D-012) prova os metadados, não a árvore. Para remover,
a CLI percorre a venv sem seguir links. Cada arquivo regular precisa estar no
RECORD de uma distribuição do lock, com hash igual (ou sem hash no RECORD,
como o próprio RECORD e o INSTALLER), ou numa lista fixa da venv:
`pyvenv.cfg`, `bin/activate*`, `bin/python*`, `lib64`, `CACHEDIR.TAG`,
`.gitignore` e `__pycache__/*.pyc` de módulos listados. Os symlinks precisam
ser os da venv (`bin/python*`, `lib64`). Qualquer outra entrada torna a venv
`manual`. Achado P1 da revisão do desenho.

### D-034 Diretórios de baixo para cima, só dentro do destino
Não há registro de quem criou cada diretório. Por isso só são removidos, com
`rmdir` de baixo para cima, os diretórios que ficam vazios dentro de
`devshell/plugins/NOME`, de `fonts/FiraCodeNerdFont` e da venv, incluindo
esses três. `rmdir` falha se o diretório não está vazio, então nada do
usuário sai. Os demais diretórios ficam, como na D-025.

### D-035 Simulação da cadeia antes de qualquer gravação
A conferência percorre as transações da mais nova para a mais antiga e mantém,
para cada caminho, o conteúdo esperado naquele ponto. Começa pelo snapshot
atual. Em cada transação, o esperado precisa ser igual ao `applied` (ou
`after`) da entrada, e passa a ser o `before` dela. Os backups com `before` são
conferidos por SHA-256. Assim, um arquivo editado é encontrado antes de
qualquer gravação, e não só quando o rollback chegasse nele. A comparação usa
exatamente a regra do `rollback_plan`: o snapshot inteiro (SHA-256, modo, uid,
gid) contra o `applied` e, nos manifestos antigos, só o SHA-256 contra o
`after`. Na transação do topo em `pending` ou `rolling-back`, o `before` também
é aceito, inclusive para os backups. O hash cobre os manifestos inteiros, como
`encode(tx)` no `rollback_plan`, e os snapshots atuais.

### D-038 Desfazer uma transação sem lock próprio
O lock da CLI não é reentrante: `flock(LOCK_EX|LOCK_NB)` num segundo `open()`
do mesmo processo falha. A lógica do `rollback()` passa para
`undo_transaction(plan, directory, tx)`, que não pega o lock, não confere
aprovação e não chama `report`, e devolve os avisos. O `rollback` e o
`rollback --all` a chamam sob o próprio lock. Achado P2 da revisão do
desenho.

### D-036 Etapas do `leave` e confirmação por etapa
O `leave` reaproveita os comandos públicos (`uninstall`, `rollback --all`),
como o `setup` faz com o `install` e o `apply`. Cada etapa recalcula o próprio
plano e só aplica com o próprio hash, depois de uma confirmação. Os
componentes saem antes da cadeia, para que o rollback dos dotfiles seja o
último passo, e o lançador sai por último entre os componentes. Decidido pelo
usuário em 2026-11-12.

### D-037 O estado fica, salvo `--purge-state`
O diretório de estado guarda o histórico e os backups. Mantê-lo por padrão
deixa consultar o que foi feito e recuperar um original. Com
`--purge-state`, o usuário pediu (2026-11-12) uma etapa final para apagá-lo
por completo. Ela só existe depois da saída completa, porque antes disso os
backups ainda são necessários, e pede a palavra `apagar`, como `substituir` e
`retirar`. A opção não aprova nada: só faz a pergunta aparecer.

### D-039 Ferramenta de mantenedor, fora da CLI
A CLI dos usuários nunca consulta a rede por versões (N-007). A revisão é um
passo de quem mantém os manifestos, rodado à mão, como a geração dos locks no
CONTRIBUTING. Ficar em `scripts/` também a tira do `setup` e do `doctor`.
Decidido pelo usuário em 2026-11-12.

### D-040 Proposta como patch, nunca gravação no checkout
O script escreve só em `--out`. O patch, com caminhos `a/` e `b/`, é revisado e
aplicado pela pessoa com `git apply`. Assim, "versões mudam por revisão de
manifesto" (AGENTS.md) continua literal: nada muda sem um diff revisado.
Decidido pelo usuário em 2026-11-12.

### D-042 Nada baixado roda, nem durante a resolução
O `uv pip compile` roda o backend de build de uma dependência que só publica
sdist para ler os metadados. Isso executaria código baixado do PyPI antes do
dry-run reprovar o lock. Por isso, o compile também usa `--no-build`. O CPython
só é listado, e com o `uv` fixado, porque a lista vem embutida no binário.
Achado P1 da revisão do desenho.

### D-041 Checksum calculado do que foi baixado
O SHA-256 do manifesto é sempre o do arquivo baixado da URL oficial. O
checksum publicado pelo projeto, quando existe, é uma segunda conferência e
não substitui o download. A proposta também passa pelo mesmo
`artifacts.members` do install: um artefato com layout novo é pego aqui, e não
na HOME de quem instala. Decidido pelo usuário em 2026-11-12.

### D-043 Atualização sem backup; desfazer é reinstalar a versão anterior
Como na D-031, só é trocado o que o recibo prova ser idêntico ao que a CLI
instalou, então a versão anterior volta reinstalando-a: voltar o checkout para
a revisão anterior e rodar `install --component X`, que acha a nova versão no
recibo e troca de volta. O pacote antigo continua no cache verificado, o que
permite isso offline enquanto o cache existir. É uma exceção registrada à regra
de backup do AGENTS.md, restrita a arquivos provados pelo recibo. Arquivos que
a versão anterior tinha e a nova não tem ficam no lugar e saem do recibo.
Decidido pelo usuário em 2026-12-08.

### D-044 Sem Chezmoi na aplicação
Ver a [ADR 005](ADR/005-sem-chezmoi.md). A renderização numa HOME temporária
conferia bytes que, com fontes só estáticas, eram por construção os mesmos de
`desired_files`. O Chezmoi continua instalável, fora dos perfis. Decidido pelo
usuário em 2026-12-08 (item S1).

### D-045 Starship musl estático, v1.27.0
A release só publica binário glibc para x86_64; o musl estático existe para
x86_64 e aarch64 e roda em glibc e musl, então o manifesto usa só ele
(`libc: any`), como o CI já fazia. A v1.28.0 tinha dois dias em 2026-12-08,
abaixo da idade mínima de 7 dias do `review-manifests.py`; fica a v1.27.0. Os
SHA-256 foram calculados do download e conferidos com os `.sha256` publicados
(D-041). O `review-manifests.py` passa a incluir o starship.

## Restrições

- `rollback --list`, o plano de poda e `--dry-run` não criam estado (AGENTS.md).
- Poda e lock seguem aprovação por hash, sem `--yes`, e o `setup` não as aciona.
- Testes em HOME/XDG/cache temporários, sem rede; o que exige rede fica no
  smoke online ou na matriz.
- Atualizar versões ou hashes é revisão de manifesto com fonte oficial (PyPI).

## Questões abertas

### Q-001 O `uv tool install` aplica os hashes do arquivo de constraints?
Respondida em 2026-11-09 por T-201 (`tests/uv_constraints.bats`, offline, uv
0.13.5): não. Com o hash da dependência transitiva errado, `uv tool install`
instalou com `--constraints`, com `UV_REQUIRE_HASHES=1` e com
`--with-requirements`; só `uv pip install --require-hashes` numa venv recusou
("Hash mismatch"). Pela D-008, o Bloco C parou e o desenho volta ao usuário.

### Q-002 Todas as dependências têm wheel para x86_64 e aarch64, glibc e musl?
Resolvida ao gerar os arquivos (T-202), conferindo os hashes do lock contra os
wheels de cada combinação de `manifests/artifacts.json`; sem wheel para alguma,
`--no-build` falharia ali e a decisão volta ao usuário. Respondida em 2026-11-09 por
T-202: os três locks resolvem com `--no-build` e hash obrigatório em
x86_64/aarch64 com glibc e musl (resolução, não execução nessas plataformas).

### Q-004 O perfil padrão sem `--profile` pode passar a ser o lembrado em todos os comandos?
Hoje é `minimal`. Scripts que chamam a CLI sem `--profile` passariam a usar os
perfis aplicados (D-015). A alternativa é lembrar só no `setup`. Respondida em
2026-11-09 pelo aceite do desenho do Bloco D: vale em todos os comandos (D-015).

### Q-003 A notificação semanal para quem editou o cron por último atende?
Por padrão, você recebe; se outra pessoa editar o cron, passa a ser ela.
Respondida em 2026-11-12 pelo usuário: atende. Com um mantenedor só, fica o
padrão do GitHub e a N-006 continua valendo. Se outra pessoa passar a editar o
workflow, reabrir e avaliar uma issue aberta por um job de falha do `schedule`,
com `issues: write` só nesse job. A desativação após 60 dias sem atividade não
gera falha e fica fora desse alerta.
