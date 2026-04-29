#!/bin/bash

# ─────────────────────────────────────────────
#  LIBRARY MANAGEMENT SYSTEM
#  Data files live in ./data/
# ─────────────────────────────────────────────

BASE_DIR="$(cd "$(dirname "$0")" && pwd)"
DATA="$BASE_DIR/data"
BOOKS="$DATA/books.txt"
USERS="$DATA/users.txt"
RENTALS="$DATA/rentals.txt"
ADMINS="$DATA/admins.txt"
REQUESTS="$DATA/requests.txt"

# ── Colour helpers ────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; DIM='\033[2m'; RESET='\033[0m'
BLUE='\033[0;34m'; MAGENTA='\033[0;35m'

# ── Utility ───────────────────────────────────
clear_screen() { clear; }

press_enter() {
    echo ""
    echo -e "${DIM}  Press Enter to continue...${RESET}"
    read -r
}

print_header() {
    clear_screen
    echo -e "${CYAN}${BOLD}"
    echo "  ╔══════════════════════════════════════════════════╗"
    echo "  ║         📚  LIBRARY MANAGEMENT SYSTEM            ║"
    echo "  ╚══════════════════════════════════════════════════╝"
    echo -e "${RESET}"
}

print_section() {
    echo -e "\n${CYAN}${BOLD}  ── $1 ──${RESET}\n"
}

print_success() { echo -e "  ${GREEN}✔  $1${RESET}"; }
print_error()   { echo -e "  ${RED}✘  $1${RESET}"; }
print_info()    { echo -e "  ${YELLOW}ℹ  $1${RESET}"; }

divider() { echo -e "  ${DIM}────────────────────────────────────────────────────${RESET}"; }

trim_value() {
    # Trim CR and surrounding spaces from interactive input.
    echo "$1" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

normalize_id() {
    # Trim and normalize IDs to uppercase.
    echo "$(trim_value "$1")" | tr '[:lower:]' '[:upper:]'
}

sanitize_int() {
    # Ensure arithmetic operands are clean integers.
    local raw
    raw=$(echo "$1" | tr -d '\r' | head -1 | tr -d '[:space:]')
    if [[ "$raw" =~ ^[0-9]+$ ]]; then
        echo "$raw"
    else
        echo 0
    fi
}

next_rental_id() {
    if [[ ! -s "$RENTALS" ]]; then echo "R0001"; return; fi
    local last
    last=$(awk -F'|' '{print $1}' "$RENTALS" | grep -oP '\d+' | sort -n | tail -1 | tr -d '\r')
    last=${last:-0}
    printf "R%04d" $((last + 1))
}

next_request_id() {
    if [[ ! -s "$REQUESTS" ]]; then echo "Q0001"; return; fi
    local last
    last=$(awk -F'|' '{print $1}' "$REQUESTS" | grep -oP '\d+' | sort -n | tail -1 | tr -d '\r')
    last=${last:-0}
    printf "Q%04d" $((last + 1))
}

days_overdue() {
    local due_date=$1
    local due_epoch now_epoch
    due_epoch=$(date -d "$due_date" +%s 2>/dev/null)
    now_epoch=$(date +%s)

    if [[ -z "$due_epoch" || -z "$now_epoch" ]]; then
        echo 0
        return
    fi

    local diff=$((now_epoch - due_epoch))
    if (( diff <= 0 )); then
        echo 0
    else
        echo $((diff / 86400))
    fi
}

request_exists() {
    local rid=$1
    awk -F'|' -v rid="$rid" '
        tolower($1) == tolower(rid) { found=1 }
        END { exit found ? 0 : 1 }
    ' "$REQUESTS" 2>/dev/null
}

has_pending_request() {
    local uid=$1 bid=$2
    awk -F'|' -v uid="$uid" -v bid="$bid" '
        NF >= 5 && $2 == bid && $3 == uid && tolower($5) == "pending" { found=1 }
        END { exit found ? 0 : 1 }
    ' "$REQUESTS" 2>/dev/null
}

list_pending_requests() {
    awk -F'|' '
        NF >= 5 && tolower($5) == "pending" { print $0 }
    ' "$REQUESTS" 2>/dev/null
}

set_request_status() {
    local rid=$1 status=$2
    local tmp
    tmp=$(mktemp)

    if awk -F'|' -v OFS='|' -v rid="$rid" -v status="$status" '
        BEGIN { updated=0 }
        {
            if (tolower($1) == tolower(rid) && NF >= 5) {
                $5 = status
                updated=1
            }
            print
        }
        END { exit updated ? 0 : 1 }
    ' "$REQUESTS" > "$tmp"; then
        mv "$tmp" "$REQUESTS"
        return 0
    fi

    rm -f "$tmp"
    return 1
}

approve_request_and_issue() {
    local rid=$1
    local req_line bid uid req_status
    req_line=$(awk -F'|' -v rid="$rid" '
        tolower($1) == tolower(rid) { print $0; exit }
    ' "$REQUESTS" 2>/dev/null)

    if [[ -z "$req_line" ]]; then
        print_error "Request '$rid' not found."
        return 1
    fi

    IFS='|' read -r _rid bid uid _req_date req_status <<< "$req_line"
    if [[ "${req_status,,}" != "pending" ]]; then
        print_error "Request '$rid' is already ${req_status}."
        return 1
    fi

    if ! user_exists "$uid"; then
        print_error "User '$uid' no longer exists."
        return 1
    fi
    if ! book_exists "$bid"; then
        print_error "Book '$bid' no longer exists."
        return 1
    fi
    if has_active_rental "$uid" "$bid"; then
        print_error "User '$uid' already has this book rented."
        return 1
    fi
    local avail; avail=$(available_copies "$bid")
    if [[ "$avail" -le 0 ]]; then
        print_error "No copies available for '$(get_book_field "$bid" 2)'."
        return 1
    fi

    local rental_id issued due
    rental_id=$(next_rental_id)
    issued=$(date +%Y-%m-%d)
    due=$(date -d "$issued +14 days" +%Y-%m-%d 2>/dev/null || date +%Y-%m-%d)
    echo "${rental_id}|${bid}|${uid}|1|${issued}|${due}|active" >> "$RENTALS"

    if set_request_status "$rid" "approved"; then
        print_success "Request '$rid' approved and book issued."
        return 0
    fi

    print_error "Book issued, but failed to update request status."
    return 1
}

list_user_active_rentals() {
    local uid=$1
    awk -F'|' -v uid="$uid" '
        NF >= 7 {
            if ($3 == uid && tolower($7) == "active") print $0
            next
        }
        NF >= 3 {
            if ($1 == uid) print "-|" $2 "|" $1 "|1|" $3 "|-|active"
        }
    ' "$RENTALS"
}

list_user_all_rentals() {
    local uid=$1
    awk -F'|' -v uid="$uid" '
        NF >= 7 {
            if ($3 == uid) print $0
            next
        }
        NF >= 3 {
            if ($1 == uid) print "-|" $2 "|" $1 "|1|" $3 "|-|active"
        }
    ' "$RENTALS"
}

list_user_requests() {
    local uid=$1
    awk -F'|' -v uid="$uid" '
        NF >= 5 && $3 == uid { print $0 }
    ' "$REQUESTS" 2>/dev/null
}

list_active_rental_records() {
    awk -F'|' '
        NF >= 7 {
            if (tolower($7) == "active") print $0
            next
        }
        NF >= 3 {
            print "-|" $2 "|" $1 "|1|" $3 "|-|active"
        }
    ' "$RENTALS"
}

count_user_active_rentals() {
    local uid=$1
    awk -F'|' -v uid="$uid" '
        NF >= 7 {
            if ($3 == uid && tolower($7) == "active") c++
            next
        }
        NF >= 3 {
            if ($1 == uid) c++
        }
        END { print c+0 }
    ' "$RENTALS" 2>/dev/null
}

has_active_rental() {
    local uid=$1 bid=$2
    awk -F'|' -v uid="$uid" -v bid="$bid" '
        NF >= 7 {
            if ($2 == bid && $3 == uid && tolower($7) == "active") found=1
            next
        }
        NF >= 3 {
            if ($1 == uid && $2 == bid) found=1
        }
        END { exit found ? 0 : 1 }
    ' "$RENTALS" 2>/dev/null
}

mark_rental_returned() {
    local uid=$1 bid=$2
    local tmp
    tmp=$(mktemp)

    if awk -F'|' -v OFS='|' -v uid="$uid" -v bid="$bid" '
        BEGIN { done=0 }
        NF >= 7 {
            if (!done && $2 == bid && $3 == uid && tolower($7) == "active") {
                $7 = "returned"
                done = 1
            }
            print
            next
        }
        NF >= 3 {
            if (!done && $1 == uid && $2 == bid) {
                done = 1
                next
            }
            print
            next
        }
        { print }
        END { exit done ? 0 : 1 }
    ' "$RENTALS" > "$tmp"; then
        mv "$tmp" "$RENTALS"
        return 0
    fi

    rm -f "$tmp"
    return 1
}

# ─────────────────────────────────────────────
#  BOOK HELPERS
#  Format: BOOK_ID|TITLE|AUTHOR|GENRE|DESCRIPTION|COPIES
# ─────────────────────────────────────────────

next_book_id() {
    if [[ ! -s "$BOOKS" ]]; then echo "B001"; return; fi
    local last
    last=$(awk -F'|' '{print $1}' "$BOOKS" | grep -oP '\d+' | sort -n | tail -1 | tr -d '\r')
    last=${last:-0}
    printf "B%03d" $((last + 1))
}

book_exists() {
    grep -qi "^$1|" "$BOOKS"
}

get_book_field() {
    # $1=id $2=field_num
    grep -i "^$1|" "$BOOKS" | head -1 | cut -d'|' -f"$2" | tr -d '\r'
}

available_copies() {
    local id=$1
    local total
    total=$(sanitize_int "$(get_book_field "$id" 6)")
    local rented
    rented=$(sanitize_int "$(awk -F'|' -v id="$id" '
        NF >= 7 {
            status = tolower($7)
            if ($2 == id && status == "active") c++
            next
        }
        NF >= 3 {
            if ($2 == id) c++
        }
        END { print c+0 }
    ' "$RENTALS" 2>/dev/null)")

    local remaining=$((total - rented))
    if (( remaining < 0 )); then
        remaining=0
    fi
    echo "$remaining"
}

display_book_card() {
    # $1 = full book line
    local line=$1
    local id title author genre desc copies avail
    id=$(echo "$line"    | cut -d'|' -f1 | tr -d '\r')
    title=$(echo "$line" | cut -d'|' -f2 | tr -d '\r')
    author=$(echo "$line"| cut -d'|' -f3 | tr -d '\r')
    genre=$(echo "$line" | cut -d'|' -f4 | tr -d '\r')
    desc=$(echo "$line"  | cut -d'|' -f5 | tr -d '\r')
    copies=$(echo "$line"| cut -d'|' -f6 | tr -d '\r')
    avail=$(available_copies "$id")

    if [[ "$avail" -le 0 ]]; then
        status="${RED}Not Available${RESET}"
    else
        status="${GREEN}Available ($avail / $copies copies)${RESET}"
    fi

    echo ""
    echo -e "  ${CYAN}${BOLD}┌─────────────────────────────────────────────────┐${RESET}"
    printf "  ${CYAN}${BOLD}│${RESET}  %-47s ${CYAN}${BOLD}│${RESET}\n" "📖  $title"
    echo -e "  ${CYAN}${BOLD}├─────────────────────────────────────────────────┤${RESET}"
    printf "  ${CYAN}${BOLD}│${RESET}  %-14s %-32s ${CYAN}${BOLD}│${RESET}\n" "ID:"     "$id"
    printf "  ${CYAN}${BOLD}│${RESET}  %-14s %-32s ${CYAN}${BOLD}│${RESET}\n" "Author:" "$author"
    printf "  ${CYAN}${BOLD}│${RESET}  %-14s %-32s ${CYAN}${BOLD}│${RESET}\n" "Genre:"  "$genre"
    echo -e "  ${CYAN}${BOLD}│${RESET}  Status:       $status"
    echo -e "  ${CYAN}${BOLD}├─────────────────────────────────────────────────┤${RESET}"
    # Word-wrap description at ~47 chars
    echo -e "  ${CYAN}${BOLD}│${RESET}  ${DIM}$(echo "$desc" | fold -s -w47)${RESET}"
    echo -e "  ${CYAN}${BOLD}└─────────────────────────────────────────────────┘${RESET}"
}

# Search books, return matching lines
search_books() {
    local term=$1 field=$2   # field: 0=any, 2=title, 3=author, 4=genre
    if [[ "$field" == "0" ]]; then
        grep -i "$term" "$BOOKS"
    else
        awk -F'|' -v t="$term" -v f="$field" 'tolower($f) ~ tolower(t)' "$BOOKS"
    fi
}

# Print a numbered result list, return array of book IDs in __RESULTS
print_search_results() {
    local results=("$@")
    __RESULTS=()
    if [[ ${#results[@]} -eq 0 ]]; then
        print_info "No books found."
        return 1
    fi
    echo ""
    echo -e "  ${BOLD}  #   Book ID   Title                          Author${RESET}"
    divider
    local i=1
    for line in "${results[@]}"; do
        local id title author avail
        id=$(echo "$line"    | cut -d'|' -f1 | tr -d '\r')
        title=$(echo "$line" | cut -d'|' -f2 | tr -d '\r')
        author=$(echo "$line"| cut -d'|' -f3 | tr -d '\r')
        avail=$(available_copies "$id")
        if [[ "$avail" -le 0 ]]; then
            avail_str="${RED}[N/A]${RESET}"
        else
            avail_str="${GREEN}[✔]${RESET}"
        fi
        printf "  ${YELLOW}%2d${RESET}   %-9s %-30s %-20s %b\n" \
            "$i" "$id" "${title:0:29}" "${author:0:19}" "$avail_str"
        __RESULTS+=("$id")
        ((i++))
    done
    divider
    return 0
}

# ─────────────────────────────────────────────
#  USER HELPERS
#  Format: USER_ID|NAME|PASSWORD
# ─────────────────────────────────────────────

next_user_id() {
    if [[ ! -s "$USERS" ]]; then echo "U001"; return; fi
    local last
    last=$(awk -F'|' '{print $1}' "$USERS" | grep -oP '\d+' | sort -n | tail -1 | tr -d '\r')
    last=${last:-0}
    printf "U%03d" $((last + 1))
}

user_exists() { 
    [[ -n $(awk -F'|' -v id="$1" '$1 == id' "$USERS" 2>/dev/null) ]]
}

get_user_name() { grep -i "^$1|" "$USERS" | cut -d'|' -f2 | tr -d '\r'; }

# ─────────────────────────────────────────────
#  AUTHENTICATION
# ─────────────────────────────────────────────

login_admin() {
    print_header
    print_section "Admin Login"
    echo -n "  Admin ID   : "; read -r aid
    echo -n "  Password   : "; read -rs apass; echo ""

    aid=$(trim_value "$aid")
    apass=$(trim_value "$apass")

    if [[ -n $(awk -F'|' -v id="$aid" -v pass="$apass" '
        {
            gsub(/\r/, "", $0)
            user=$1; pwd=$2
            gsub(/^[ \t]+|[ \t]+$/, "", user)
            gsub(/^[ \t]+|[ \t]+$/, "", pwd)
            if (tolower(user) == tolower(id) && pwd == pass) {
                print $0
                exit
            }
        }
    ' "$ADMINS" 2>/dev/null) ]]; then
        print_success "Welcome, Admin!"
        sleep 1
        admin_menu "$aid"
    else
        print_error "Invalid credentials."
        sleep 1
    fi
}

login_user() {
    print_header
    print_section "User Login"
    echo -n "  Student ID : "; read -r uid
    echo -n "  Password   : "; read -rs upass; echo ""

    uid=$(trim_value "$uid")
    upass=$(trim_value "$upass")

    if [[ -n $(awk -F'|' -v id="$uid" -v pass="$upass" '
        {
            gsub(/\r/, "", $0)
            user=$1; pwd=$3
            gsub(/^[ \t]+|[ \t]+$/, "", user)
            gsub(/^[ \t]+|[ \t]+$/, "", pwd)
            if (user == id && pwd == pass) {
                print $0
                exit
            }
        }
    ' "$USERS" 2>/dev/null) ]]; then
        local name; name=$(get_user_name "$uid")
        print_success "Welcome, $name!"
        sleep 1
        user_menu "$uid"
    else
        print_error "Invalid credentials."
        sleep 1
    fi
}

# ─────────────────────────────────────────────
#  ADMIN MENU & FUNCTIONS
# ─────────────────────────────────────────────

admin_menu() {
    local aid=$1
    while true; do
        print_header
        echo -e "  ${BOLD}${MAGENTA}  ADMIN PANEL${RESET}  ${DIM}(ID: $aid)${RESET}\n"
        echo -e "  ${YELLOW}  1${RESET}  Add a Book"
        echo -e "  ${YELLOW}  2${RESET}  Remove a Book"
        echo -e "  ${YELLOW}  3${RESET}  View All Books"
        echo -e "  ${YELLOW}  4${RESET}  Search Books"
        echo -e "  ${YELLOW}  5${RESET}  Add a User"
        echo -e "  ${YELLOW}  6${RESET}  Remove a User"
        echo -e "  ${YELLOW}  7${RESET}  View All Users"
        echo -e "  ${YELLOW}  8${RESET}  Issue a Book to User"
        echo -e "  ${YELLOW}  9${RESET}  Return a Book from User"
        echo -e "  ${YELLOW} 10${RESET}  View All Active Rentals"
        echo -e "  ${YELLOW} 11${RESET}  Pending Request"
        echo -e "  ${YELLOW}  0${RESET}  Logout"
        echo ""
        echo -n "  Choose: "; read -r choice
        case $choice in
            1) admin_add_book ;;
            2) admin_remove_book ;;
            3) admin_view_all_books ;;
            4) admin_search_books ;;
            5) admin_add_user ;;
            6) admin_remove_user ;;
            7) admin_view_all_users ;;
            8) admin_issue_book ;;
            9) admin_return_book ;;
           10) admin_view_rentals ;;
           11) admin_pending_requests ;;
            0) return ;;
            *) print_error "Invalid option."; sleep 1 ;;
        esac
    done
}

admin_add_book() {
    print_header; print_section "Add New Book"
    local id; id=$(next_book_id)
    echo -e "  ${DIM}New Book ID: $id${RESET}\n"
    echo -n "  Title       : "; read -r title
    echo -n "  Author      : "; read -r author
    echo -n "  Genre       : "; read -r genre
    echo -n "  Description : "; read -r desc
    echo -n "  No. of Copies: "; read -r copies

    if [[ -z "$title" || -z "$author" || -z "$copies" ]]; then
        print_error "Title, Author and Copies are required."; press_enter; return
    fi
    if ! [[ "$copies" =~ ^[0-9]+$ ]]; then
        print_error "Copies must be a number."; press_enter; return
    fi

    echo "${id}|${title}|${author}|${genre}|${desc}|${copies}" >> "$BOOKS"
    print_success "Book '$title' added with ID $id."
    press_enter
}

admin_remove_book() {
    print_header; print_section "Remove Book"
    echo -n "  Enter Book ID to remove: "; read -r bid
    bid=$(normalize_id "$bid")
    if ! book_exists "$bid"; then
        print_error "Book ID '$bid' not found."; press_enter; return
    fi
    local title; title=$(get_book_field "$bid" 2)
    echo -e "  ${YELLOW}Remove: $title ($bid)?${RESET}  [y/N] "; read -r confirm
    if [[ "$confirm" =~ ^[Yy]$ ]]; then
        sed -i "/^${bid}|/Id" "$BOOKS"
        sed -i "/^[^|]*|${bid}|/d" "$RENTALS"
        print_success "Book removed."
    else
        print_info "Cancelled."
    fi
    press_enter
}

admin_view_all_books() {
    print_header; print_section "All Books"
    if [[ ! -s "$BOOKS" ]]; then
        print_info "No books in the system."; press_enter; return
    fi
    while IFS= read -r line; do
        display_book_card "$line"
    done < "$BOOKS"
    press_enter
}

admin_search_books() {
    print_header; print_section "Search Books"
    echo -n "  Search term: "; read -r term
    mapfile -t results < <(search_books "$term" 0)
    print_search_results "${results[@]}" || { press_enter; return; }
    echo ""
    echo -n "  Enter number to view details (0 to go back): "; read -r sel
    if [[ "$sel" =~ ^[1-9][0-9]*$ && "$sel" -le "${#__RESULTS[@]}" ]]; then
        local bid="${__RESULTS[$((sel-1))]}"
        local line; line=$(grep -i "^${bid}|" "$BOOKS")
        display_book_card "$line"
    fi
    press_enter
}

admin_add_user() {
    print_header; print_section "Add New User"
    echo -n "  Student ID : "; read -r uid
    uid=$(normalize_id "$uid")

    if [[ -z "$uid" ]]; then
        print_error "Student ID cannot be empty."; press_enter; return
    fi
    if user_exists "$uid"; then
        print_error "Student ID '$uid' is already registered."; press_enter; return
    fi

    echo -n "  Full Name  : "; read -r name
    echo -n "  Password   : "; read -rs pass; echo ""
    echo -n "  Confirm Pw : "; read -rs pass2; echo ""

    if [[ -z "$name" || -z "$pass" ]]; then
        print_error "Name and password are required."; press_enter; return
    fi
    if [[ "$pass" != "$pass2" ]]; then
        print_error "Passwords do not match."; press_enter; return
    fi

    echo "${uid}|${name}|${pass}" >> "$USERS"
    print_success "User '$name' registered with Student ID $uid."
    press_enter
}

admin_remove_user() {
    print_header; print_section "Remove User"
    echo -n "  Enter User ID to remove: "; read -r uid
    uid=$(normalize_id "$uid")
    if ! user_exists "$uid"; then
        print_error "User ID '$uid' not found."; press_enter; return
    fi
    local name; name=$(get_user_name "$uid")
    echo -e "  ${YELLOW}Remove user: $name ($uid)?${RESET}  [y/N] "; read -r confirm
    if [[ "$confirm" =~ ^[Yy]$ ]]; then
        sed -i "/^${uid}|/Id" "$USERS"
        sed -i "/^[^|]*|[^|]*|${uid}|/d" "$RENTALS"
        sed -i "/^${uid}|/d" "$RENTALS"
        print_success "User removed."
    else
        print_info "Cancelled."
    fi
    press_enter
}

admin_view_all_users() {
    print_header; print_section "All Users"
    if [[ ! -s "$USERS" ]]; then
        print_info "No users in the system."; press_enter; return
    fi
    printf "  ${BOLD}%-10s %-25s %-10s${RESET}\n" "User ID" "Name" "Rented"
    divider
    while IFS='|' read -r uid name _; do
        local rented; rented=$(count_user_active_rentals "$uid")
        printf "  %-10s %-25s %-10s\n" "$uid" "$name" "$rented book(s)"
    done < "$USERS"
    press_enter
}

admin_issue_book() {
    print_header; print_section "Issue Book to User"
    echo -n "  User ID  : "; read -r uid
    uid=$(normalize_id "$uid")
    if ! user_exists "$uid"; then
        print_error "User '$uid' not found."; press_enter; return
    fi
    echo -n "  Book ID  : "; read -r bid
    bid=$(normalize_id "$bid")
    if ! book_exists "$bid"; then
        print_error "Book '$bid' not found."; press_enter; return
    fi
    if has_active_rental "$uid" "$bid"; then
        print_error "User already has this book rented."; press_enter; return
    fi
    local avail; avail=$(available_copies "$bid")
    if [[ "$avail" -le 0 ]]; then
        print_error "No copies available for '$(get_book_field "$bid" 2)'."; press_enter; return
    fi
    local rid; rid=$(next_rental_id)
    local date_issued; date_issued=$(date +%Y-%m-%d)
    local due_date
    due_date=$(date -d "$date_issued +14 days" +%Y-%m-%d 2>/dev/null || date +%Y-%m-%d)
    echo "${rid}|${bid}|${uid}|1|${date_issued}|${due_date}|active" >> "$RENTALS"
    print_success "Book '$(get_book_field "$bid" 2)' issued to '$(get_user_name "$uid")'."
    press_enter
}

admin_return_book() {
    print_header; print_section "Process Book Return"
    echo -n "  User ID  : "; read -r uid
    uid=$(normalize_id "$uid")
    echo -n "  Book ID  : "; read -r bid
    bid=$(normalize_id "$bid")
    if ! has_active_rental "$uid" "$bid"; then
        print_error "No matching rental record found."; press_enter; return
    fi
    if mark_rental_returned "$uid" "$bid"; then
        print_success "Return processed for '$(get_book_field "$bid" 2)'."
    else
        print_error "Could not process return."
    fi
    press_enter
}

admin_view_rentals() {
    print_header; print_section "Active Rentals"
    if [[ ! -s "$RENTALS" ]]; then
        print_info "No active rentals."; press_enter; return
    fi
    printf "  ${BOLD}%-8s %-10s %-24s %-10s %-28s %-12s %-12s${RESET}\n" \
        "Rent ID" "User ID" "User Name" "Book ID" "Book Title" "Issued" "Due"
    divider
    local active
    mapfile -t active < <(list_active_rental_records)
    if [[ ${#active[@]} -eq 0 ]]; then
        print_info "No active rentals."; press_enter; return
    fi
    for rental in "${active[@]}"; do
        local rid bid uid _qty issued due _status name title
        IFS='|' read -r rid bid uid _qty issued due _status <<< "$rental"
        name=$(get_user_name "$uid")
        title=$(get_book_field "$bid" 2)
        printf "  %-8s %-10s %-24s %-10s %-28s %-12s %-12s\n" \
            "$rid" "$uid" "${name:0:23}" "$bid" "${title:0:27}" "$issued" "$due"
    done
    press_enter
}

admin_pending_requests() {
    while true; do
        print_header; print_section "Pending Request"
        local pending
        mapfile -t pending < <(list_pending_requests)

        if [[ ${#pending[@]} -eq 0 ]]; then
            print_info "No pending requests."
            press_enter
            return
        fi

        printf "  ${BOLD}%-8s %-10s %-24s %-10s %-28s %-12s${RESET}\n" \
            "Req ID" "User ID" "User Name" "Book ID" "Book Title" "Req Date"
        divider
        for req in "${pending[@]}"; do
            local rid bid uid req_date _status name title
            IFS='|' read -r rid bid uid req_date _status <<< "$req"
            name=$(get_user_name "$uid")
            title=$(get_book_field "$bid" 2)
            printf "  %-8s %-10s %-24s %-10s %-28s %-12s\n" \
                "$rid" "$uid" "${name:0:23}" "$bid" "${title:0:27}" "$req_date"
        done

        echo ""
        echo -e "  ${YELLOW}  1${RESET}  Approve by Request ID"
        echo -e "  ${YELLOW}  2${RESET}  Decline by Request ID"
        echo -e "  ${YELLOW}  3${RESET}  Approve All"
        echo -e "  ${YELLOW}  0${RESET}  Back"
        echo ""
        echo -n "  Choose: "; read -r choice

        case $choice in
            1)
                echo -n "  Enter Request ID: "; read -r rid
                rid=$(normalize_id "$rid")
                approve_request_and_issue "$rid"
                press_enter
                ;;
            2)
                echo -n "  Enter Request ID: "; read -r rid
                rid=$(normalize_id "$rid")
                if ! request_exists "$rid"; then
                    print_error "Request '$rid' not found."
                else
                    local req_status
                    req_status=$(awk -F'|' -v rid="$rid" '
                        tolower($1) == tolower(rid) { print tolower($5); exit }
                    ' "$REQUESTS" 2>/dev/null)
                    if [[ "$req_status" != "pending" ]]; then
                        print_error "Request '$rid' is already ${req_status}."
                    elif set_request_status "$rid" "declined"; then
                        print_success "Request '$rid' declined."
                    else
                        print_error "Could not decline request '$rid'."
                    fi
                fi
                press_enter
                ;;
            3)
                local approved=0 skipped=0
                for req in "${pending[@]}"; do
                    local rid
                    rid=$(echo "$req" | cut -d'|' -f1)
                    if approve_request_and_issue "$rid" >/dev/null; then
                        ((approved++))
                    else
                        ((skipped++))
                    fi
                done
                print_success "Approved: $approved"
                if (( skipped > 0 )); then
                    print_info "Skipped: $skipped (unavailable/already rented/invalid records)."
                fi
                press_enter
                ;;
            0) return ;;
            *) print_error "Invalid option."; sleep 1 ;;
        esac
    done
}

# ─────────────────────────────────────────────
#  USER MENU & FUNCTIONS
# ─────────────────────────────────────────────

user_menu() {
    local uid=$1
    
    while true; do
        local name; name=$(get_user_name "$uid")
        print_header
        echo -e "  ${BOLD}${GREEN}  STUDENT PORTAL${RESET}  ${DIM}$name ($uid)${RESET}\n"
        echo -e "  ${YELLOW}  1${RESET}  Search Books by Title"
        echo -e "  ${YELLOW}  2${RESET}  Search Books by Author"
        echo -e "  ${YELLOW}  3${RESET}  Search Books by Genre"
        echo -e "  ${YELLOW}  4${RESET}  Browse All Books"
        echo -e "  ${YELLOW}  5${RESET}  My Current Rentals"
        echo -e "  ${YELLOW}  6${RESET}  Return a Book"
        echo -e "  ${YELLOW}  7${RESET}  Update Name"
        echo -e "  ${YELLOW}  8${RESET}  Change Password"
        echo -e "  ${YELLOW}  9${RESET}  Request a Book by ID"
        echo -e "  ${YELLOW} 10${RESET}  View Fine"
        echo -e "  ${YELLOW} 11${RESET}  View Total History"
        echo -e "  ${YELLOW}  0${RESET}  Logout"
        echo ""
        echo -n "  Choose: "; read -r choice
        case $choice in
            1) user_search "title"  "$uid" ;;
            2) user_search "author" "$uid" ;;
            3) user_search "genre"  "$uid" ;;
            4) user_browse_all      "$uid" ;;
            5) user_my_rentals      "$uid" ;;
            6) user_return_book     "$uid" ;;
            7) user_update_name     "$uid" ;;
            8) user_change_password "$uid" ;;
            9) user_request_book    "$uid" ;;
           10) user_view_fine       "$uid" ;;
           11) user_view_history    "$uid" ;;
            0) return ;;
            *) print_error "Invalid option."; sleep 1 ;;
        esac
    done
}

user_search() {
    local mode=$1 uid=$2
    print_header
    case $mode in
        title)  print_section "Search by Title";  field=2 ;;
        author) print_section "Search by Author"; field=3 ;;
        genre)  print_section "Search by Genre";  field=4 ;;
    esac
    echo -n "  Enter $mode: "; read -r term
    mapfile -t results < <(search_books "$term" "$field")
    print_search_results "${results[@]}" || { press_enter; return; }

    while true; do
        echo ""
        echo -n "  Select a number to view details (0 to go back): "; read -r sel
        [[ "$sel" == "0" ]] && return
        if [[ "$sel" =~ ^[1-9][0-9]*$ && "$sel" -le "${#__RESULTS[@]}" ]]; then
            local bid="${__RESULTS[$((sel-1))]}"
            local line; line=$(grep -i "^${bid}|" "$BOOKS")
            display_book_card "$line"
            press_enter
            return
        else
            print_error "Invalid selection."
        fi
    done
}

user_browse_all() {
    local uid=$1
    print_header; print_section "All Books"
    if [[ ! -s "$BOOKS" ]]; then
        print_info "No books in the library yet."; press_enter; return
    fi
    mapfile -t all_books < "$BOOKS"
    print_search_results "${all_books[@]}"
    echo ""
    echo -n "  Select a number to view details (0 to go back): "; read -r sel
    if [[ "$sel" =~ ^[1-9][0-9]*$ && "$sel" -le "${#__RESULTS[@]}" ]]; then
        local bid="${__RESULTS[$((sel-1))]}"
        local line; line=$(grep -i "^${bid}|" "$BOOKS")
        display_book_card "$line"
    fi
    press_enter
}

user_my_rentals() {
    local uid=$1
    print_header; print_section "My Current Rentals"
    local rentals
    mapfile -t rentals < <(list_user_active_rentals "$uid")
    if [[ ${#rentals[@]} -eq 0 ]]; then
        print_info "You have no active rentals."; press_enter; return
    fi
    local i=1
    for rental in "${rentals[@]}"; do
        local _rid bid _uid _qty date due _status title author
        IFS='|' read -r _rid bid _uid _qty date due _status <<< "$rental"
        title=$(get_book_field  "$bid" 2)
        author=$(get_book_field "$bid" 3)
        printf "  ${YELLOW}%2d${RESET}   %-10s %-30s %-22s  ${DIM}Issued: %s  Due: %s${RESET}\n" \
            "$i" "$bid" "${title:0:29}" "${author:0:21}" "$date" "$due"
        ((i++))
    done
    press_enter
}

user_return_book() {
    local uid=$1
    print_header; print_section "Return a Book"
    mapfile -t rentals < <(list_user_active_rentals "$uid")
    if [[ ${#rentals[@]} -eq 0 ]]; then
        print_info "You have no books to return."; press_enter; return
    fi
    echo ""
    local i=1
    declare -a bid_list=()
    for rental in "${rentals[@]}"; do
        local _rid bid _uid _qty _issued _due _status title
        IFS='|' read -r _rid bid _uid _qty _issued _due _status <<< "$rental"
        title=$(get_book_field "$bid" 2)
        printf "  ${YELLOW}%2d${RESET}   %-10s %s\n" "$i" "$bid" "$title"
        bid_list+=("$bid")
        ((i++))
    done
    echo ""
    echo -n "  Select number to return (0 to cancel): "; read -r sel
    if [[ "$sel" == "0" ]]; then return; fi
    if [[ "$sel" =~ ^[1-9][0-9]*$ && "$sel" -le "${#bid_list[@]}" ]]; then
        local bid="${bid_list[$((sel-1))]}"
        if mark_rental_returned "$uid" "$bid"; then
            print_success "'$(get_book_field "$bid" 2)' returned successfully."
        else
            print_error "Could not process return."
        fi
    else
        print_error "Invalid selection."
    fi
    press_enter
}

user_update_name() {
    local uid=$1
    print_header; print_section "Update Name"
    echo -n "  Enter new name : "; read -r new_name
    if [[ -z "$new_name" ]]; then
        print_error "Name cannot be empty."; press_enter; return
    fi
    local pass; pass=$(grep -i "^${uid}|" "$USERS" | head -1 | cut -d'|' -f3 | tr -d '\r')
    sed -i "s,^${uid}|.*,${uid}|${new_name}|${pass},i" "$USERS"
    print_success "Name updated successfully!"
    press_enter
}

user_change_password() {
    local uid=$1
    print_header; print_section "Change Password"
    echo -n "  Enter current password : "; read -rs curr_pass; echo ""
    local actual_pass; actual_pass=$(grep -i "^${uid}|" "$USERS" | head -1 | cut -d'|' -f3 | tr -d '\r')
    if [[ "$curr_pass" != "$actual_pass" ]]; then
        print_error "Incorrect password."; press_enter; return
    fi
    echo -n "  Enter new password     : "; read -rs new_pass; echo ""
    echo -n "  Confirm new password   : "; read -rs confirm_pass; echo ""
    
    if [[ -z "$new_pass" ]]; then
        print_error "Password cannot be empty."; press_enter; return
    fi
    if [[ "$new_pass" != "$confirm_pass" ]]; then
        print_error "Passwords do not match."; press_enter; return
    fi
    
    local name; name=$(get_user_name "$uid")
    sed -i "s,^${uid}|.*,${uid}|${name}|${new_pass},i" "$USERS"
    print_success "Password updated successfully!"
    press_enter
}

user_request_book() {
    local uid=$1
    print_header; print_section "Request a Book"
    echo -n "  Enter Book ID to request: "; read -r bid
    bid=$(normalize_id "$bid")

    if ! book_exists "$bid"; then
        print_error "Book '$bid' not found."; press_enter; return
    fi
    if has_active_rental "$uid" "$bid"; then
        print_error "You already have this book rented."; press_enter; return
    fi
    if has_pending_request "$uid" "$bid"; then
        print_error "You already have a pending request for this book."; press_enter; return
    fi

    local rid req_date
    rid=$(next_request_id)
    req_date=$(date +%Y-%m-%d)
    echo "${rid}|${bid}|${uid}|${req_date}|pending" >> "$REQUESTS"
    print_success "Request submitted. Request ID: $rid"
    press_enter
}

user_view_fine() {
    local uid=$1
    print_header; print_section "My Fine"
    local rentals
    mapfile -t rentals < <(list_user_active_rentals "$uid")

    if [[ ${#rentals[@]} -eq 0 ]]; then
        print_info "No active rentals. Your total fine is 0 tk."
        press_enter
        return
    fi

    printf "  ${BOLD}%-10s %-30s %-12s %-8s %-10s${RESET}\n" \
        "Book ID" "Book Title" "Due Date" "Overdue" "Fine"
    divider

    local total_fine=0
    for rental in "${rentals[@]}"; do
        local _rid bid _uid qty _issued due _status title overdue_days fine
        IFS='|' read -r _rid bid _uid qty _issued due _status <<< "$rental"
        title=$(get_book_field "$bid" 2)
        qty=$(sanitize_int "$qty")
        overdue_days=$(days_overdue "$due")
        fine=$((overdue_days * 2 * qty))
        total_fine=$((total_fine + fine))
        printf "  %-10s %-30s %-12s %-8s %-10s\n" \
            "$bid" "${title:0:29}" "$due" "${overdue_days}d" "${fine} tk"
    done
    divider
    echo -e "  ${BOLD}Total Fine: ${RED}${total_fine} tk${RESET}"
    press_enter
}

user_view_history() {
    local uid=$1
    print_header; print_section "My Total History"

    local rentals requests
    mapfile -t rentals < <(list_user_all_rentals "$uid")
    mapfile -t requests < <(list_user_requests "$uid")

    local total_rentals=${#rentals[@]}
    local active_count=0 returned_count=0
    local pending_count=0 approved_count=0 declined_count=0

    for rental in "${rentals[@]}"; do
        local _rid _bid _uid _qty _issued _due status
        IFS='|' read -r _rid _bid _uid _qty _issued _due status <<< "$rental"
        case "${status,,}" in
            active) ((active_count++)) ;;
            returned) ((returned_count++)) ;;
        esac
    done

    for req in "${requests[@]}"; do
        local _rqid _rbid _ruid _rdate rstatus
        IFS='|' read -r _rqid _rbid _ruid _rdate rstatus <<< "$req"
        case "${rstatus,,}" in
            pending) ((pending_count++)) ;;
            approved) ((approved_count++)) ;;
            declined) ((declined_count++)) ;;
        esac
    done

    echo -e "  ${BOLD}Summary${RESET}"
    divider
    printf "  %-34s %s\n" "Total books borrowed:" "$total_rentals"
    printf "  %-34s %s\n" "Currently borrowed (active):" "$active_count"
    printf "  %-34s %s\n" "Returned/read books:" "$returned_count"
    printf "  %-34s %s\n" "Total requests submitted:" "${#requests[@]}"
    printf "  %-34s %s\n" "Pending requests:" "$pending_count"
    printf "  %-34s %s\n" "Approved requests:" "$approved_count"
    printf "  %-34s %s\n" "Declined requests:" "$declined_count"

    if [[ ${#rentals[@]} -gt 0 ]]; then
        echo ""
        echo -e "  ${BOLD}Borrow History${RESET}"
        divider
        printf "  ${BOLD}%-8s %-10s %-30s %-12s %-12s %-10s${RESET}\n" \
            "Rent ID" "Book ID" "Book Title" "Issued" "Due" "Status"
        for rental in "${rentals[@]}"; do
            local rid bid _uid qty issued due status title
            IFS='|' read -r rid bid _uid qty issued due status <<< "$rental"
            title=$(get_book_field "$bid" 2)
            printf "  %-8s %-10s %-30s %-12s %-12s %-10s\n" \
                "$rid" "$bid" "${title:0:29}" "$issued" "$due" "${status,,}"
        done
    else
        echo ""
        print_info "No borrow history found yet."
    fi

    if [[ ${#requests[@]} -gt 0 ]]; then
        echo ""
        echo -e "  ${BOLD}Request History${RESET}"
        divider
        printf "  ${BOLD}%-8s %-10s %-30s %-12s %-10s${RESET}\n" \
            "Req ID" "Book ID" "Book Title" "Req Date" "Status"
        for req in "${requests[@]}"; do
            local rid bid _uid req_date status title
            IFS='|' read -r rid bid _uid req_date status <<< "$req"
            title=$(get_book_field "$bid" 2)
            printf "  %-8s %-10s %-30s %-12s %-10s\n" \
                "$rid" "$bid" "${title:0:29}" "$req_date" "${status,,}"
        done
    else
        echo ""
        print_info "No request history found yet."
    fi

    press_enter
}

# ─────────────────────────────────────────────
#  MAIN MENU
# ─────────────────────────────────────────────

init() {
    mkdir -p "$DATA"
    touch "$BOOKS" "$USERS" "$RENTALS" "$REQUESTS"
    [[ ! -f "$ADMINS" ]] && echo "admin|admin123" > "$ADMINS"
    
    # Strip carriage returns to avoid errors in WSL/bash
    for f in "$BOOKS" "$USERS" "$RENTALS" "$ADMINS" "$REQUESTS"; do
        if [[ -f "$f" ]]; then
            sed -i 's/\r$//' "$f"
        fi
    done
}

main_menu() {
    while true; do
        print_header
        echo -e "  ${BOLD}  Welcome! Please choose your login type:${RESET}\n"
        echo -e "  ${CYAN}  1${RESET}   Student / User Login"
        echo -e "  ${CYAN}  2${RESET}   Admin Login"
        echo -e "  ${CYAN}  0${RESET}   Exit"
        echo ""
        echo -n "  Choose: "; read -r choice
        case $choice in
            1) login_user  ;;
            2) login_admin ;;
            0) clear_screen; echo -e "\n  ${GREEN}Goodbye!${RESET}\n"; exit 0 ;;
            *) print_error "Invalid option."; sleep 1 ;;
        esac
    done
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    init
    main_menu
fi
