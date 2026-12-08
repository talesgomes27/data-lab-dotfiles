# shellcheck shell=bash
# Orquestra os comandos públicos; aprovação e transações permanecem nos helpers.
setup_values() {
    devshell_python -c 'import json,sys;value=json.load(sys.stdin)[sys.argv[1]];[print(item) for item in value] if isinstance(value,list) else print(value)' "$1"
}

setup_confirm() {
    local answer
    printf '%s [s/N] ' "$1" >&2
    IFS= read -r answer || return 1
    [[ ${answer,,} == s || ${answer,,} == sim ]]
}

setup_cancel() {
    printf 'Setup cancelado. Etapas já concluídas foram preservadas.\n' >&2
    return 1
}

setup_inspect() {
    devshell_python "$ROOT/lib/setup.py" inspect "$@"
}

setup_show() {
    devshell_python "$ROOT/lib/setup.py" show
}

setup_path() {
    local directory
    while IFS= read -r directory; do
        case ":$PATH:" in *":$directory:"*) ;; *) export PATH="$directory:$PATH" ;; esac
    done < <(devshell_python "$ROOT/dotfiles/dot_config/devshell/safe-path.py" "$HOME/.local/bin")
}

# R-100: o lançador é opcional; recusar segue para o doctor, e um lançador de outro checkout não é trocado aqui.
setup_launcher() {
    local plan state hash
    plan=$("$ROOT/bin/devshell" install --component devshell --json)
    state=$(printf '%s' "$plan" | devshell_python -c 'import json,sys
f=json.load(sys.stdin)["files"]
print("conflict" if any(e["conflict"] for e in f) else "write" if any(e["action"]=="write" for e in f) else "ok")')
    case "$state" in
        ok) return 0 ;;
        conflict)
            printf 'Comando devshell: ~/.local/bin já tem um lançador diferente (outro checkout?); revise com install --component devshell.\n'
            return 0
            ;;
    esac
    "$ROOT/bin/devshell" install --component devshell
    if setup_confirm 'Instalar o comando devshell em ~/.local/bin, apontando para este checkout?'; then
        hash=$(printf '%s' "$plan" | setup_values approval)
        "$ROOT/bin/devshell" install --component devshell --approve "$hash" >/dev/null
        printf 'Comando devshell instalado.\n'
    else
        printf 'Comando devshell não instalado; use ./bin/devshell neste checkout.\n'
    fi
}

setup_environment() {
    local inspection plan hash target answer count dry_run=$1
    local -a packages components options=(--profile "$DEVSHELL_PROFILES") replacement=()
    local removals forgets retire_note
    [[ "$DEVSHELL_OFFLINE" == 0 ]] || options+=(--offline)
    setup_path
    # R-041: o resumo vem antes de qualquer pergunta; cada etapa recalcula o próprio plano depois.
    inspection=$(setup_inspect --summary)
    if ((dry_run)); then
        if [[ "$DEVSHELL_JSON" == 1 ]]; then printf '%s\n' "$inspection"; else printf '%s\n' "$inspection" | setup_show; fi
        return
    fi
    printf '%s\n' "$inspection" | setup_show
    [[ $(printf '%s' "$inspection" | devshell_python -c 'import json,sys;print(json.load(sys.stdin)["summary"]["nothing_to_do"])') == False ]] || return 0
    [[ -z $(printf '%s' "$inspection" | setup_values blockers) ]] || fail 'resolva os bloqueios apresentados e execute setup novamente' 3
    mapfile -t packages < <(printf '%s' "$inspection" | setup_values native_command)
    if ((DEVSHELL_OFFLINE && ${#packages[@]})); then fail 'offline: pacotes nativos ausentes; instale-os manualmente antes de continuar' 3; fi
    count=$(printf '%s' "$inspection" | devshell_python -c 'import json,sys;print(len(json.load(sys.stdin)["permissions"]))')
    if ((count)); then
        printf '%s' "$inspection" | devshell_python -c 'import json,sys;sys.exit(any(not item["repairable"] for item in json.load(sys.stdin)["permissions"]))' || fail 'há caminhos que exigem correção manual; nenhum modo foi alterado' 3
        setup_confirm 'Retirar escrita de grupo/outros somente dos caminhos apresentados?' || {
            setup_cancel
            return 1
        }
        printf '%s' "$inspection" | devshell_python "$ROOT/lib/setup.py" repair
        setup_path
        inspection=$(setup_inspect)
        printf '%s\n' "$inspection" | setup_show
        [[ -z $(printf '%s' "$inspection" | setup_values blockers) ]] || fail 'resolva os bloqueios apresentados antes de continuar' 3
        mapfile -t packages < <(printf '%s' "$inspection" | setup_values native_command)
    fi
    if ((${#packages[@]})); then
        local -a administrator=()
        if ((EUID != 0)); then
            command -v sudo >/dev/null || fail 'sudo ausente: execute o comando administrativo apresentado manualmente' 3
            administrator=(sudo --)
        fi
        printf 'Comando administrativo: ' >&2
        printf '%q ' "${administrator[@]}" "${packages[@]}" >&2
        printf '\n' >&2
        setup_confirm 'Executar este comando com privilégios administrativos?' || {
            setup_cancel
            return 1
        }
        "${administrator[@]}" "${packages[@]}"
        inspection=$(setup_inspect)
        [[ -z $(printf '%s' "$inspection" | setup_values blockers) ]] || fail 'ferramenta incompatível após instalação; veja setup --dry-run' 3
        [[ -z $(printf '%s' "$inspection" | setup_values native_command) ]] || fail 'ainda há pacotes ausentes; veja setup --dry-run' 3
    fi
    setup_path
    mapfile -t components < <(printf '%s' "$inspection" | setup_values user_components)
    for target in "${components[@]}"; do
        plan=$("$ROOT/bin/devshell" install --component "$target" "${options[@]}" --json)
        # R-042: componente já conforme não pergunta nem instala.
        if [[ $(printf '%s' "$plan" | setup_values pending) == False ]]; then
            printf 'Componente %s em dia; nada a instalar.\n' "$target"
            continue
        fi
        printf '%s\n' "$plan" | setup_show
        setup_confirm "Instalar/verificar o componente $target conforme este plano?" || {
            setup_cancel
            return 1
        }
        hash=$(printf '%s' "$plan" | setup_values approval)
        "$ROOT/bin/devshell" install --component "$target" "${options[@]}" --approve "$hash"
        setup_path
    done
    plan=$("$ROOT/bin/devshell" plan "${options[@]}" --json)
    # R-053: órfãos contam como trabalho da etapa; com eles, "Registrar os perfis" nunca aparece.
    read -r count removals forgets < <(printf '%s' "$plan" | devshell_python -c 'import json,sys
d=json.load(sys.stdin);r=d.get("retire",[]);m=sum(x["action"]=="remove" for x in r)
print(sum(x["action"]=="write" for x in d["files"])+len(r),m,len(r)-m)')
    if ((count)); then
        printf '%s\n' "$plan" | setup_show
        "$ROOT/bin/devshell" diff "${options[@]}"
        retire_note=''
        ((removals + forgets == 0)) || retire_note=" ($removals arquivo(s) a remover, $forgets só saem do registro)"
        setup_confirm "Aplicar os dotfiles apresentados, com backup, e lembrar os perfis $DEVSHELL_PROFILES?$retire_note" || {
            setup_cancel
            return 1
        }
        if ((removals)); then
            # Remover arquivos pede a própria palavra, como substituir (incidente do R-046).
            printf 'Serão removidos %s arquivo(s) fora dos perfis, com backup. Para confirmar, digite retirar: ' "$removals" >&2
            IFS= read -r answer || {
                setup_cancel
                return 1
            }
            [[ "$answer" == retirar ]] || {
                setup_cancel
                return 1
            }
        fi
        count=$(printf '%s' "$plan" | devshell_python -c 'import json,sys;print(sum(item["conflict"] for item in json.load(sys.stdin)["files"]))')
        if ((count)); then
            printf 'Há %s conflito(s). Para substituir os arquivos existentes com backup, digite substituir: ' "$count" >&2
            IFS= read -r answer || {
                setup_cancel
                return 1
            }
            [[ "$answer" == substituir ]] || {
                setup_cancel
                return 1
            }
            replacement=(--replace-existing)
        fi
        hash=$(printf '%s' "$plan" | setup_values approval)
        "$ROOT/bin/devshell" apply "${options[@]}" --approve "$hash" "${replacement[@]}"
    else
        printf 'Dotfiles já correspondem ao perfil.\n'
        # R-040: registrar os perfis também é escrita e tem confirmação própria (AGENTS.md).
        if [[ $(printf '%s' "$plan" | setup_values profiles_recorded) == False ]]; then
            if setup_confirm "Registrar os perfis $DEVSHELL_PROFILES como lembrados para os próximos comandos?"; then
                hash=$(printf '%s' "$plan" | setup_values approval)
                "$ROOT/bin/devshell" apply "${options[@]}" --approve "$hash" >/dev/null
                printf 'Perfis registrados.\n'
            else
                printf 'Perfis não registrados; os próximos comandos continuam pedindo --profile.\n'
            fi
        fi
    fi
    setup_launcher
    "$ROOT/bin/devshell" doctor "${options[@]}"
    printf 'Setup concluído. Inicie zsh quando desejar; a shell de login foi preservada.\n'
}
