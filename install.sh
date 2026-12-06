#!/usr/bin/env bash
set -u

LIST_URL="${LIST_URL:-https://ungip.github.io/archinstaller/packages.yaml}"
CONFIG_URL="${CONFIG_URL:-https://ungip.github.io/archinstaller/config.yaml}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || pwd)"

LOCAL_YAML="${1:-./packages.yaml}"
if [ ! -f "$LOCAL_YAML" ] && [ -f "$SCRIPT_DIR/packages.yaml" ]; then
  LOCAL_YAML="$SCRIPT_DIR/packages.yaml"
fi

LOCAL_CONFIG_YAML="${2:-./config.yaml}"
if [ ! -f "$LOCAL_CONFIG_YAML" ] && [ -f "$SCRIPT_DIR/config.yaml" ]; then
  LOCAL_CONFIG_YAML="$SCRIPT_DIR/config.yaml"
fi

if [ "$(id -u)" -eq 0 ]; then
  echo "Fehler: Bitte nicht als root ausführen (makepkg/yay benötigt einen normalen Benutzer)." >&2
  exit 1
fi

# YAML-Datei lokal oder via curl laden (setzt _LOADED_YAML, damit URL-Korrekturen erhalten bleiben)
_LOADED_YAML=""
load_yaml_source() {
  local local_path="$1" url="$2" required="$3" data=""
  _LOADED_YAML=""
  if [ -f "$local_path" ]; then
    _LOADED_YAML="$(cat "$local_path")"
    return 0
  fi
  if data="$(curl -fsSL "$url" 2>/dev/null)" && ! printf '%s' "$data" | grep -qiE '<!doctype html>|<html'; then
    _LOADED_YAML="$data"
    return 0
  fi
  if [ "$required" -eq 1 ]; then
    if printf '%s' "$data" | grep -qiE '<!doctype html>|<html'; then
      if [ -e /dev/tty ]; then
        echo "[Hinweis] $url lieferte eine HTML-/Login-Seite statt packages.yaml (geschützte URL?)." >/dev/tty
        local custom_base=""
        IFS= read -r -p "Hosting-/GitHub-Basis-URL eingeben (z. B. https://ungip.github.io/archinstaller) oder [Enter] Abbruch: " custom_base </dev/tty
        custom_base="$(printf '%s' "$custom_base" | sed -e 's/\r//g' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
        custom_base="${custom_base%/}"
        custom_base="${custom_base%/install.sh}"
        custom_base="${custom_base%/packages.yaml}"
        custom_base="${custom_base%/config.yaml}"
        custom_base="${custom_base%/}"
        if [ -n "$custom_base" ]; then
          if [[ "$custom_base" =~ ^https?://github\.com/([^/]+)/([^/]+)/(blob|tree|raw)/([^/]+)(/(.*))?$ ]]; then
            local gh_sub="${BASH_REMATCH[6]%/}"
            custom_base="https://raw.githubusercontent.com/${BASH_REMATCH[1]}/${BASH_REMATCH[2]}/${BASH_REMATCH[4]}${gh_sub:+/$gh_sub}"
          elif [[ "$custom_base" =~ ^https?://github\.com/([^/]+)/([^/]+)$ ]]; then
            custom_base="https://raw.githubusercontent.com/${BASH_REMATCH[1]}/${BASH_REMATCH[2]}/main"
          fi
          LIST_URL="${custom_base}/packages.yaml"
          CONFIG_URL="${custom_base}/config.yaml"
          if data="$(curl -fsSL "$LIST_URL" 2>/dev/null)" && ! printf '%s' "$data" | grep -qiE '<!doctype html>|<html'; then
            _LOADED_YAML="$data"
            return 0
          fi
          url="$LIST_URL"
        fi
      fi
      if printf '%s' "$data" | grep -qiE '<!doctype html>|<html'; then
        echo "Fehler: Statt packages.yaml wurde von $url eine HTML-/Login-Seite geladen (URL geschützt?)." >&2
      else
        echo "Fehler: Paketliste konnte nicht von $url geladen werden." >&2
      fi
      echo "Tipp: In der App die Hosting-/GitHub-URL speichern oder LIST_URL=... übergeben." >&2
    else
      echo "Fehler: Paketliste konnte nicht von $url geladen werden." >&2
    fi
    return 1
  fi
  return 0
}

load_yaml_source "$LOCAL_YAML" "$LIST_URL" 1 || exit 1
YAML_DATA="$_LOADED_YAML"
load_yaml_source "$LOCAL_CONFIG_YAML" "$CONFIG_URL" 0
CONFIG_YAML_DATA="$_LOADED_YAML"

# Kategorien, Subkategorien und Pakete einlesen (P|state|kategorie|paket bzw. G|state|kategorie|sub|pkgs)
PARSED_ITEMS=()
while IFS= read -r line; do
  [ -n "$line" ] && PARSED_ITEMS+=("$line")
done < <(printf '%s\n' "$YAML_DATA" | awk '
  function indent_of(s,   t) { t=s; gsub(/\t/, "  ", t); match(t, /^ */); return RLENGTH }
  function flush_sub() {
    if (in_sub == 1 && length(sub_pkgs) > 0) printf "G|%d|%s|%s|%s\n", sub_state, cat, sub_name, sub_pkgs
    in_sub=0; sub_indent=-1; sub_name=""; sub_pkgs=""
  }
  BEGIN { mode=""; cat="Allgemein"; cat_indent=-1; in_sub=0; sub_indent=-1 }
  /^categories:/ { flush_sub(); mode="cat"; cat_indent=-1; next }
  /^packages:/ { flush_sub(); mode="legacy"; cat="Allgemein"; next }
  /^[^[:space:]#]/ { flush_sub(); mode=""; next }
  /^[[:space:]]*$/ || /^[[:space:]]*\[\][[:space:]]*$/ { next }

  mode == "cat" && /^[[:space:]]+[^-#[:space:]][^:]*:/ {
    ind = indent_of($0); line = $0
    sub(/^[[:space:]]+/, "", line); sub(/:.*/, "", line)
    gsub(/[[:space:]|]+/, " ", line); gsub(/^ +| +$/, "", line)
    flush_sub()
    if (cat_indent == -1 || ind <= cat_indent) { cat_indent = ind; cat = line }
    else { in_sub = 1; sub_indent = ind; sub_name = line; sub_state = 1 }
    next
  }
  mode == "cat" && /^[[:space:]]*#[[:space:]]*[^-#[:space:]][^:]*:[[:space:]]*(#.*)?$/ {
    ind = indent_of($0)
    if (cat_indent != -1 && ind > cat_indent) {
      flush_sub(); line = $0
      sub(/^[[:space:]]*#[[:space:]]*/, "", line); sub(/:.*/, "", line)
      gsub(/[[:space:]|]+/, " ", line); gsub(/^ +| +$/, "", line)
      in_sub = 1; sub_indent = ind; sub_name = line; sub_state = 0
    }
    next
  }
  mode == "legacy" && /^[[:space:]]*#[[:space:]]*[^-]/ {
    line = $0; sub(/^[[:space:]]*#[[:space:]]*/, "", line); gsub(/[[:space:]]+$/, "", line)
    if (length(line) > 0) cat = line
    next
  }
  (mode == "cat" || mode == "legacy") && /^[[:space:]]*(#[[:space:]]*)?-[[:space:]]+/ {
    ind = indent_of($0); pkg = $0
    is_enabled = (pkg ~ /^[[:space:]]*#/ ? 0 : 1)
    sub(/^[[:space:]]*(#[[:space:]]*)?-[[:space:]]+/, "", pkg)
    sub(/[[:space:]]*#.*$/, "", pkg); gsub(/["\047[:space:]]/, "", pkg)
    if (length(pkg) == 0) next
    if (in_sub == 1 && ind > sub_indent) sub_pkgs = (sub_pkgs == "" ? pkg : sub_pkgs "," pkg)
    else { flush_sub(); printf "P|%d|%s|%s\n", is_enabled, cat, pkg }
    next
  }
  END { flush_sub() }
')

# Config-Einträge aus config.yaml einlesen:
# C|enabled|Config|name|file|section|sudo|create_if_missing|line1	line2...
if [ -n "$CONFIG_YAML_DATA" ]; then
  while IFS= read -r cline; do
    [ -n "$cline" ] && PARSED_ITEMS+=("$cline")
  done < <(printf '%s\n' "$CONFIG_YAML_DATA" | awk '
    function indent_of(s,   t) {
      t = s
      gsub(/\t/, "  ", t)
      match(t, /^ */)
      return RLENGTH
    }
    function unquote(s) {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
      if ((substr(s,1,1) == "\"" && substr(s,length(s),1) == "\"") || (substr(s,1,1) == "\047" && substr(s,length(s),1) == "\047")) {
        s = substr(s, 2, length(s)-2)
      }
      gsub(/\\"/, "\"", s)
      gsub(/\\\\/, "\\", s)
      return s
    }
    function flush_cfg() {
      if (has_item == 1 && length(c_name) > 0 && length(c_file) > 0 && length(c_lines) > 0) {
        printf "C|%d|Config|%s|%s|%s|%d|%d|%s\n", c_enabled, c_name, c_file, c_section, c_sudo, c_create, c_lines
      }
      has_item = 0; in_lines = 0; item_indent = -1; lines_indent = -1
      c_name = ""; c_file = ""; c_section = ""; c_sudo = 0; c_create = 1; c_enabled = 1; c_lines = ""
    }
    BEGIN { in_cfg = 0; has_item = 0; flush_cfg() }
    /^[[:space:]]*$/ || /^[[:space:]]*#/ { next }
    /^configs:/ { flush_cfg(); in_cfg = 1; next }
    /^[^[:space:]]/ { flush_cfg(); in_cfg = 0; next }
    in_cfg == 1 && /^[[:space:]]*-[[:space:]]+name:[[:space:]]*/ {
      flush_cfg()
      has_item = 1
      item_indent = indent_of($0)
      val = $0
      sub(/^[[:space:]]*-[[:space:]]+name:[[:space:]]*/, "", val)
      c_name = unquote(val)
      gsub(/[|]/, " ", c_name)
      next
    }
    in_cfg == 1 && has_item == 1 && in_lines == 1 && /^[[:space:]]+-[[:space:]]+/ {
      if (indent_of($0) > lines_indent) {
        lval = $0
        sub(/^[[:space:]]*-[[:space:]]+/, "", lval)
        lval = unquote(lval)
        gsub(/\t/, " ", lval)
        if (length(lval) > 0) {
          c_lines = (c_lines == "" ? lval : c_lines "\t" lval)
        }
        next
      }
    }
    in_cfg == 1 && has_item == 1 && /^[[:space:]]+[a-zA-Z0-9_]+:/ {
      in_lines = 0
      k = $0
      sub(/^[[:space:]]+/, "", k)
      v = k
      sub(/:.*/, "", k)
      sub(/^[^:]*:[[:space:]]*/, "", v)
      v = unquote(v)
      if (k == "name") { c_name = v; gsub(/[|]/, " ", c_name) }
      else if (k == "file") { c_file = v; gsub(/[|]/, "", c_file) }
      else if (k == "section") { c_section = v; gsub(/[|\[\]]/, "", c_section) }
      else if (k == "sudo") { c_sudo = (tolower(v) == "true" ? 1 : 0) }
      else if (k == "create_if_missing") { c_create = (tolower(v) == "true" ? 1 : 0) }
      else if (k == "enabled") { c_enabled = (tolower(v) == "false" ? 0 : 1) }
      else if (k == "lines") { in_lines = 1; lines_indent = indent_of($0) }
      next
    }
    END { flush_cfg() }
  ')
fi

if [ "${#PARSED_ITEMS[@]}" -eq 0 ]; then
  echo "Fehler: Weder Pakete noch Config-Einträge gefunden." >&2
  exit 1
fi

# Datenstrukturen für die TUI aufbauen
CAT_NAMES=()
declare -A CAT_ITEM_INDICES
ITEM_KIND=()
ITEM_LABEL=()
ITEM_PKGS=()
ITEM_SELECTED=()
CFG_FILE=()
CFG_SECTION=()
CFG_SUDO=()
CFG_CREATE=()
CFG_LINES=()

for entry in "${PARSED_ITEMS[@]}"; do
  IFS='|' read -r kind state cat field4 field5 field6 field7 field8 field9 <<< "$entry"
  if [ -z "${CAT_ITEM_INDICES[$cat]+x}" ]; then
    CAT_NAMES+=("$cat")
    CAT_ITEM_INDICES[$cat]=""
  fi

  idx="${#ITEM_KIND[@]}"
  ITEM_KIND+=("$kind")
  ITEM_LABEL+=("$field4")
  ITEM_SELECTED+=("$state")
  if [ "$kind" = "C" ]; then
    ITEM_PKGS+=("$field5")
    CFG_FILE[$idx]="$field5"
    CFG_SECTION[$idx]="$field6"
    CFG_SUDO[$idx]="$field7"
    CFG_CREATE[$idx]="$field8"
    CFG_LINES[$idx]="$field9"
  elif [ "$kind" = "G" ]; then
    ITEM_PKGS+=("$field5")
  else
    ITEM_PKGS+=("$field4")
  fi

  CAT_ITEM_INDICES[$cat]+="${CAT_ITEM_INDICES[$cat]:+ }$idx"
done

run_tui() {
  local cur_cat=0
  local cur_row=0
  local num_cats="${#CAT_NAMES[@]}"

  cleanup_tui() {
    printf '\e[?25h\e[?1049l' >/dev/tty 2>/dev/null || true
  }
  trap cleanup_tui EXIT INT TERM

  printf '\e[?1049h\e[?25l' >/dev/tty

  while true; do
    local term_rows=24 term_cols=110
    if read -r term_rows term_cols < <(stty size </dev/tty 2>/dev/null); then
      :
    fi

    local active_cat_name="${CAT_NAMES[$cur_cat]}"
    read -ra cur_cat_items <<< "${CAT_ITEM_INDICES[$active_cat_name]}"
    local cur_cat_len="${#cur_cat_items[@]}"
    if [ "$cur_row" -ge "$cur_cat_len" ]; then
      cur_row=$(( cur_cat_len > 0 ? cur_cat_len - 1 : 0 ))
    fi

    local total_selected=0
    for s in "${ITEM_SELECTED[@]}"; do
      [ "$s" -eq 1 ] && total_selected=$(( total_selected + 1 ))
    done

    local out="\e[2J\e[H"
    out+="\e[1;36marchinstaller TUI\e[0m  |  AUR-Helfer: \e[1myay-bin\e[0m  |  Ausgewählt: \e[1;32m${total_selected}\e[0m / ${#ITEM_KIND[@]} Einträge\n"
    out+="\e[2m[a] Alles auswählen  [n] Nichts auswählen  [c] Kategorie  [Leertaste] Umschalten  [Enter] Ausführen  [q] Abbruch\e[0m\n"

    local min_col_w=24
    local cols_per_row=$num_cats
    local max_cols=$(( (term_cols - 2) / min_col_w ))
    [ "$max_cols" -lt 1 ] && max_cols=1
    [ "$max_cols" -gt 3 ] && max_cols=3
    [ "$cols_per_row" -gt "$max_cols" ] && cols_per_row="$max_cols"
    local col_w=$(( (term_cols - 2) / cols_per_row ))
    local name_max=$(( col_w - 6 ))
    [ "$name_max" -lt 8 ] && name_max=8

    local row_offset=4
    local ci=0
    while [ "$ci" -lt "$num_cats" ] && [ "$row_offset" -lt "$(( term_rows - 1 ))" ]; do
      local batch_end=$(( ci + cols_per_row ))
      [ "$batch_end" -gt "$num_cats" ] && batch_end="$num_cats"
      local max_lines=0
      local col_idx=0

      local j=$ci
      while [ "$j" -lt "$batch_end" ]; do
        local cname="${CAT_NAMES[$j]}"
        read -ra citems <<< "${CAT_ITEM_INDICES[$cname]}"
        local clen="${#citems[@]}"

        local csel=0
        for iidx in "${citems[@]}"; do
          [ "${ITEM_SELECTED[$iidx]}" -eq 1 ] && csel=$(( csel + 1 ))
        done

        local x_pos=$(( 2 + col_idx * col_w ))
        local title="${cname:0:$(( col_w - 8 ))} (${csel}/${clen})"
        if [ "$j" -eq "$cur_cat" ]; then
          out+="\e[${row_offset};${x_pos}H\e[1;36m> ${title}\e[0m"
        else
          out+="\e[${row_offset};${x_pos}H\e[1m  ${title}\e[0m"
        fi

        local sep_row=$(( row_offset + 1 ))
        if [ "$sep_row" -lt "$term_rows" ]; then
          local sep_line
          printf -v sep_line '%*s' "$(( col_w - 2 ))" ''
          sep_line="${sep_line// /-}"
          out+="\e[${sep_row};${x_pos}H\e[2m${sep_line}\e[0m"
        fi

        local draw_row=$(( row_offset + 2 ))
        local r=0
        for iidx in "${citems[@]}"; do
          [ "$draw_row" -ge "$term_rows" ] && break
          local ikind="${ITEM_KIND[$iidx]}"
          local ilabel="${ITEM_LABEL[$iidx]}"
          local mark="[ ]" mark_color="\e[2m" title="$ilabel"
          if [ "${ITEM_SELECTED[$iidx]}" -eq 1 ]; then
            mark="[x]"; mark_color="\e[32m"
          fi
          if [ "$ikind" = "G" ]; then
            IFS=',' read -ra gpkgs <<< "${ITEM_PKGS[$iidx]}"
            title="${ilabel:0:$(( name_max - 4 ))} (${#gpkgs[@]})"
          else
            title="${ilabel:0:$name_max}"
          fi

          if [ "$j" -eq "$cur_cat" ] && [ "$r" -eq "$cur_row" ]; then
            out+="\e[${draw_row};${x_pos}H\e[7m${mark} ${title}\e[0m"
          elif [ "$ikind" = "P" ]; then
            out+="\e[${draw_row};${x_pos}H${mark_color}${mark}\e[0m ${title}"
          else
            out+="\e[${draw_row};${x_pos}H${mark_color}${mark}\e[0m \e[1m${title}\e[0m"
          fi
          draw_row=$(( draw_row + 1 ))

          if [ "$ikind" = "C" ] && [ "$draw_row" -lt "$term_rows" ]; then
            out+="\e[${draw_row};${x_pos}H\e[2m    ${CFG_FILE[$iidx]:0:$(( col_w - 6 ))}\e[0m"
            draw_row=$(( draw_row + 1 ))
          elif [ "$ikind" = "G" ]; then
            local joined="${ITEM_PKGS[$iidx]//,/, }"
            local wrap_w=$(( col_w - 6 ))
            [ "$wrap_w" -lt 10 ] && wrap_w=10
            while [ -n "$joined" ] && [ "$draw_row" -lt "$term_rows" ]; do
              out+="\e[${draw_row};${x_pos}H\e[2m    ${joined:0:$wrap_w}\e[0m"
              joined="${joined:$wrap_w}"
              draw_row=$(( draw_row + 1 ))
            done
          fi
          r=$(( r + 1 ))
        done

        local used_lines=$(( draw_row - row_offset - 2 ))
        [ "$used_lines" -gt "$max_lines" ] && max_lines="$used_lines"

        col_idx=$(( col_idx + 1 ))
        j=$(( j + 1 ))
      done

      row_offset=$(( row_offset + max_lines + 4 ))
      ci="$batch_end"
    done

    printf '%b' "$out" >/dev/tty

    local key="" rest=""
    IFS= read -rsn1 key </dev/tty
    if [[ "$key" == $'\x1b' ]]; then
      IFS= read -rsn2 -t 0.05 rest </dev/tty || rest=""
      key+="$rest"
    fi

    case "$key" in
      $'\x1b[A'|k|K)
        if [ "$cur_row" -gt 0 ]; then
          cur_row=$(( cur_row - 1 ))
        fi
        ;;
      $'\x1b[B'|j|J)
        if [ "$cur_row" -lt $(( cur_cat_len - 1 )) ]; then
          cur_row=$(( cur_row + 1 ))
        fi
        ;;
      $'\x1b[C'|l|L|$'\t')
        cur_cat=$(( (cur_cat + 1) % num_cats ))
        ;;
      $'\x1b[D'|h|H)
        cur_cat=$(( (cur_cat - 1 + num_cats) % num_cats ))
        ;;
      " ")
        if [ "$cur_cat_len" -gt 0 ]; then
          local target_idx="${cur_cat_items[$cur_row]}"
          ITEM_SELECTED[$target_idx]=$(( 1 - ITEM_SELECTED[$target_idx] ))
        fi
        ;;
      a|A)
        for idx in "${!ITEM_SELECTED[@]}"; do
          ITEM_SELECTED[$idx]=1
        done
        ;;
      n|N)
        for idx in "${!ITEM_SELECTED[@]}"; do
          ITEM_SELECTED[$idx]=0
        done
        ;;
      c|C)
        if [ "$cur_cat_len" -gt 0 ]; then
          local all_on=1
          for iidx in "${cur_cat_items[@]}"; do
            if [ "${ITEM_SELECTED[$iidx]}" -eq 0 ]; then
              all_on=0
              break
            fi
          done
          local next_val=$(( 1 - all_on ))
          for iidx in "${cur_cat_items[@]}"; do
            ITEM_SELECTED[$iidx]="$next_val"
          done
        fi
        ;;
      "")
        cleanup_tui
        trap - EXIT INT TERM
        return 0
        ;;
      q|Q)
        cleanup_tui
        trap - EXIT INT TERM
        echo "Installation abgebrochen."
        exit 0
        ;;
    esac
  done
}

_run_as() {
  local use_sudo="$1"; shift
  if [ "$use_sudo" -eq 1 ]; then sudo "$@"; else "$@"; fi
}

apply_config_entry() {
  local cname="$1" raw_file="$2" section="$3" use_sudo="$4" create_missing="$5" raw_lines="$6"
  local target_file=""
  case "$raw_file" in
    "~/"*) target_file="$HOME/${raw_file#\~/}" ;;
    /*) target_file="$raw_file" ;;
    *) target_file="$HOME/$raw_file" ;;
  esac

  if [ -d "$target_file" ]; then
    echo "[Fehler] $cname ($target_file): Ziel ist ein Verzeichnis, keine Datei." >&2
    return 1
  fi

  local file_existed=1
  if [ ! -e "$target_file" ]; then
    file_existed=0
    if [ "$create_missing" -eq 0 ]; then
      echo "[Fehler] $cname ($target_file): Zieldatei existiert nicht." >&2
      return 1
    fi
  fi

  local tmp_work tmp_next tmp_status
  tmp_work="$(mktemp)" tmp_next="$(mktemp)" tmp_status="$(mktemp)"

  if [ "$file_existed" -eq 1 ]; then
    local read_sudo=0
    [ "$use_sudo" -eq 1 ] && [ ! -r "$target_file" ] && read_sudo=1
    if ! _run_as "$read_sudo" cat "$target_file" > "$tmp_work" 2>/dev/null; then
      echo "[Fehler] $cname ($target_file): Datei konnte nicht gelesen werden (fehlende Leserechte)." >&2
      rm -f "$tmp_work" "$tmp_next" "$tmp_status"
      return 1
    fi
  fi

  local is_new_or_empty=0
  [ ! -s "$tmp_work" ] && is_new_or_empty=1

  CFG_LINES="$raw_lines" CFG_SECTION="$section" CFG_NEW_FILE="$is_new_or_empty" CFG_STAT_FILE="$tmp_status" awk '
    function trim(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); return s }
    function kv_split(s,   p) {
      p = index(s, "=")
      _k = trim(substr(s, 1, p - 1))
      _v = trim(substr(s, p + 1))
    }
    function line_matches(raw_tr, k, is_commented,   clean) {
      clean = raw_tr
      if (is_commented) sub(/^#[[:space:]]*/, "", clean)
      if (t_val[k] !~ /#/) sub(/[[:space:]]*#.*$/, "", clean)
      clean = trim(clean)
      if (t_iskv[k]) {
        if (clean !~ "^" t_key[k] "[[:space:]]*=") return 0
        if (is_commented) return 2
        kv_split(clean)
        return (_v == t_val[k] ? 1 : 2)
      }
      if (is_commented) return (tolower(clean) == tolower(t_raw[k]) ? 2 : 0)
      return (clean == t_raw[k] ? 1 : 0)
    }
    function flush_missing(   k) {
      for (k = 1; k <= tcount; k++) {
        if (t_state[k] == "") {
          out[++out_n] = t_raw[k]
          t_state[k] = "CHANGED"
        }
      }
    }
    function emit_status(overall,   k) {
      print overall > stat_file
      for (k = 1; k <= tcount; k++) {
        print (t_state[k] == "CHANGED" ? "C|" : "A|") t_raw[k] > stat_file
      }
      close(stat_file)
    }
    BEGIN {
      sec = trim(ENVIRON["CFG_SECTION"])
      new_file = (ENVIRON["CFG_NEW_FILE"] == "1" ? 1 : 0)
      stat_file = ENVIRON["CFG_STAT_FILE"]
      rc = split(ENVIRON["CFG_LINES"], raw_arr, "\t")
      tcount = 0
      for (i = 1; i <= rc; i++) {
        s = trim(raw_arr[i])
        if (s == "") continue
        tcount++
        t_raw[tcount] = s
        t_state[tcount] = ""
        if (s ~ /^[A-Za-z0-9_.-]+[[:space:]]*=/) {
          t_iskv[tcount] = 1
          kv_split(s)
          t_key[tcount] = _k; t_val[tcount] = _v
        } else {
          t_iskv[tcount] = 0
        }
      }
      n = 0
    }
    { lines[++n] = $0 }
    END {
      in_s = (sec == "" ? 1 : 0); sec_found = in_s
      for (i = 1; i <= n; i++) {
        tr = trim(lines[i])
        if (sec != "" && tr ~ /^\[.*\]$/) {
          sn = tr; gsub(/^\[|\]$/, "", sn); sn = trim(sn)
          if (sn == sec) { in_s = 1; sec_found = 1 } else { in_s = 0 }
          continue
        }
        if (in_s == 1 && tr !~ /^#/) {
          for (k = 1; k <= tcount; k++) {
            if (t_state[k] == "" && line_matches(tr, k, 0) == 1) t_state[k] = "ALREADY"
          }
        }
      }

      if (sec != "" && sec_found == 0) {
        if (new_file == 1) {
          print "[" sec "]"
          for (k = 1; k <= tcount; k++) { print t_raw[k]; t_state[k] = "CHANGED" }
          emit_status("CHANGED"); exit 0
        }
        print "NO_SECTION" > stat_file; close(stat_file); exit 0
      }

      all_already = 1
      for (k = 1; k <= tcount; k++) if (t_state[k] != "ALREADY") all_already = 0
      if (all_already == 1) {
        for (i = 1; i <= n; i++) print lines[i]
        emit_status("ALREADY"); exit 0
      }

      in_s = (sec == "" ? 1 : 0); out_n = 0
      for (i = 1; i <= n; i++) {
        raw = lines[i]; tr = trim(raw)
        if (sec != "" && tr ~ /^\[.*\]$/) {
          sn = tr; gsub(/^\[|\]$/, "", sn); sn = trim(sn)
          if (in_s == 1) flush_missing()
          in_s = (sn == sec ? 1 : 0)
          out[++out_n] = raw
          continue
        }
        replaced = 0
        if (in_s == 1) {
          is_c = (tr ~ /^#/ ? 1 : 0)
          for (k = 1; k <= tcount; k++) {
            if (t_state[k] == "" && line_matches(tr, k, is_c) == 2) {
              out[++out_n] = t_raw[k]
              t_state[k] = "CHANGED"
              replaced = 1
              break
            }
          }
        }
        if (!replaced) out[++out_n] = raw
      }
      if (in_s == 1) flush_missing()

      for (i = 1; i <= out_n; i++) print out[i]
      emit_status("CHANGED")
    }
  ' "$tmp_work" > "$tmp_next"

  local st="" changed_items=() already_items=()
  while IFS= read -r sline; do
    if [ -z "$st" ]; then st="$sline"
    elif [[ "$sline" == C\|* ]]; then changed_items+=("${sline#C|}")
    elif [[ "$sline" == A\|* ]]; then already_items+=("${sline#A|}")
    fi
  done < "$tmp_status"

  if [ "$st" = "NO_SECTION" ]; then
    echo "[Fehler] $cname ($target_file): Sektion [$section] wurde in der Datei nicht gefunden." >&2
    rm -f "$tmp_work" "$tmp_next" "$tmp_status"
    return 1
  fi

  if [ "$st" = "ALREADY" ] && [ "$file_existed" -eq 1 ]; then
    echo "[Bereits enthalten] $cname ($target_file): Alle Änderungen (${#already_items[@]}) waren schon enthalten."
    rm -f "$tmp_work" "$tmp_next" "$tmp_status"
    return 0
  fi

  if [ "$file_existed" -eq 0 ]; then
    if ! _run_as "$use_sudo" mkdir -p "$(dirname "$target_file")" 2>/dev/null; then
      echo "[Fehler] $cname ($target_file): Verzeichnis konnte nicht erstellt werden (fehlende Rechte/sudo)." >&2
      rm -f "$tmp_work" "$tmp_next" "$tmp_status"
      return 1
    fi
  fi

  if ! _run_as "$use_sudo" tee "$target_file" >/dev/null < "$tmp_next" 2>/dev/null; then
    echo "[Fehler] $cname ($target_file): Konnte nicht geschrieben werden (fehlende Schreibrechte/sudo)." >&2
    rm -f "$tmp_work" "$tmp_next" "$tmp_status"
    return 1
  fi

  rm -f "$tmp_work" "$tmp_next" "$tmp_status"

  local changed_str
  changed_str="$(printf '%s, ' "${changed_items[@]}")"
  changed_str="${changed_str%, }"
  if [ "$file_existed" -eq 0 ]; then
    echo "[Geändert] $cname ($target_file): Datei neu erstellt und übernommen ($changed_str)"
  elif [ "${#already_items[@]}" -gt 0 ]; then
    local already_str
    already_str="$(printf '%s, ' "${already_items[@]}")"
    already_str="${already_str%, }"
    echo "[Geändert] $cname ($target_file): Übernommen ($changed_str) | Bereits enthalten ($already_str)"
  else
    echo "[Geändert] $cname ($target_file): Übernommen ($changed_str)"
  fi
  return 0
}

if [ -e /dev/tty ]; then
  run_tui
fi

SELECTED_CONFIG_INDICES=()
SELECTED_PACKAGES=()
declare -A SEEN_SELECTED

for idx in "${!ITEM_KIND[@]}"; do
  if [ "${ITEM_SELECTED[$idx]}" -eq 1 ]; then
    if [ "${ITEM_KIND[$idx]}" = "C" ]; then
      SELECTED_CONFIG_INDICES+=("$idx")
    else
      IFS=',' read -ra expanded <<< "${ITEM_PKGS[$idx]}"
      for pkg in "${expanded[@]}"; do
        if [ -n "$pkg" ] && [ -z "${SEEN_SELECTED[$pkg]+x}" ]; then
          SEEN_SELECTED[$pkg]=1
          SELECTED_PACKAGES+=("$pkg")
        fi
      done
    fi
  fi
done

if [ "${#SELECTED_CONFIG_INDICES[@]}" -eq 0 ] && [ "${#SELECTED_PACKAGES[@]}" -eq 0 ]; then
  echo "Weder Pakete noch Config-Änderungen ausgewählt."
  exit 0
fi

FAILED_CONFIGS=()
if [ "${#SELECTED_CONFIG_INDICES[@]}" -gt 0 ]; then
  echo "Prüfe und übernehme Config-Änderungen..."
  for cidx in "${SELECTED_CONFIG_INDICES[@]}"; do
    if ! apply_config_entry "${ITEM_LABEL[$cidx]}" "${CFG_FILE[$cidx]}" "${CFG_SECTION[$cidx]}" "${CFG_SUDO[$cidx]}" "${CFG_CREATE[$cidx]}" "${CFG_LINES[$cidx]}"; then
      FAILED_CONFIGS+=("${ITEM_LABEL[$cidx]}")
    fi
  done
fi

print_progress_bar() {
  local current="$1"
  local total="$2"
  local label="$3"
  local width=28
  local percent=0
  local filled=0
  if [ "$total" -gt 0 ]; then
    percent=$(( current * 100 / total ))
    filled=$(( current * width / total ))
  fi
  local empty=$(( width - filled ))
  local bar_fill="" bar_empty=""
  if [ "$filled" -gt 0 ]; then
    printf -v bar_fill '%*s' "$filled" ''
    bar_fill="${bar_fill// /#}"
  fi
  if [ "$empty" -gt 0 ]; then
    printf -v bar_empty '%*s' "$empty" ''
    bar_empty="${bar_empty// /-}"
  fi
  printf '[%s%s] %3d%% (%d/%d) %s\n' "$bar_fill" "$bar_empty" "$percent" "$current" "$total" "$label"
}

step_wait_dots() {
  local msg="$1"
  local seconds="${2:-3}"
  printf '%s' "$msg"
  local s=0
  while [ "$s" -lt "$seconds" ]; do
    sleep 1
    printf '.'
    s=$(( s + 1 ))
  done
  printf '\n'
}

FAILED_PKGS=()
if [ "${#SELECTED_PACKAGES[@]}" -gt 0 ]; then
  echo ""
  step_wait_dots "Checke ob yay installiert ist" 3
  if command -v yay >/dev/null 2>&1; then
    echo "[OK] yay ist installiert."
  else
    echo "[Info] yay wurde nicht gefunden -> installiere yay-bin..."
    echo "  -> Schritt 1/2: Installiere Abhängigkeiten (git, base-devel)..."
    if ! sudo pacman -S --needed --noconfirm git base-devel; then
      echo "[Fehler] Abhängigkeiten (git, base-devel) konnten nicht installiert werden." >&2
      exit 1
    fi
    echo "[OK] Abhängigkeiten installiert."

    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT

    echo "  -> Schritt 2/2: Lade yay-bin aus dem AUR und baue Paket..."
    if ! git clone "https://aur.archlinux.org/yay-bin.git" "$TMP_DIR/yay-bin" || ! (cd "$TMP_DIR/yay-bin" && makepkg -si --noconfirm); then
      echo "[Fehler] yay-bin konnte nicht installiert werden." >&2
      exit 1
    fi
    echo "[OK] yay-bin ist jetzt installiert."
  fi

  TOTAL_PKGS="${#SELECTED_PACKAGES[@]}"
  INSTALLED_COUNT=0
  ALREADY_PKG_COUNT=0
  pkg_idx=0

  echo ""
  echo "Prüfe und installiere $TOTAL_PKGS Pakete..."
  print_progress_bar 0 "$TOTAL_PKGS" "Starte Paketverarbeitung"

  for pkg in "${SELECTED_PACKAGES[@]}"; do
    pkg_idx=$(( pkg_idx + 1 ))
    if command -v pacman >/dev/null 2>&1 && pacman -Qq "$pkg" >/dev/null 2>&1; then
      ALREADY_PKG_COUNT=$(( ALREADY_PKG_COUNT + 1 ))
      print_progress_bar "$pkg_idx" "$TOTAL_PKGS" "[Bereits installiert] $pkg"
    else
      print_progress_bar "$(( pkg_idx - 1 ))" "$TOTAL_PKGS" "Installiere $pkg..."
      if yay -S --needed --noconfirm "$pkg"; then
        INSTALLED_COUNT=$(( INSTALLED_COUNT + 1 ))
        print_progress_bar "$pkg_idx" "$TOTAL_PKGS" "[Installiert] $pkg"
      else
        echo "[Fehler] Installation von '$pkg' fehlgeschlagen." >&2
        FAILED_PKGS+=("$pkg")
        print_progress_bar "$pkg_idx" "$TOTAL_PKGS" "[Fehlgeschlagen] $pkg"
      fi
    fi
  done

  echo "Paket-Zusammenfassung: $INSTALLED_COUNT installiert, $ALREADY_PKG_COUNT bereits installiert, ${#FAILED_PKGS[@]} fehlgeschlagen."
fi

if [ "${#FAILED_CONFIGS[@]}" -gt 0 ] || [ "${#FAILED_PKGS[@]}" -gt 0 ]; then
  echo "" >&2
  [ "${#FAILED_CONFIGS[@]}" -gt 0 ] && echo "Fehlgeschlagene Configs: ${FAILED_CONFIGS[*]}" >&2
  [ "${#FAILED_PKGS[@]}" -gt 0 ] && echo "Fehlgeschlagene Pakete: ${FAILED_PKGS[*]}" >&2
  exit 1
fi

echo "Fertig: Alle ausgewählten Aufgaben wurden erfolgreich abgeschlossen."
