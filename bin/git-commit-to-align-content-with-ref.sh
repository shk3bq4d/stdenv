#!/usr/bin/env bash
# ex: set filetype=sh fenc=utf-8 expandtab ts=4 sw=4 :
##
##Usage:  __SCRIPT__ [REF6
##configures whatever action with whatever config
##    REF: defaults to master
##
## Author: Jeff Malone, 27 Nov 2026
##

set -Eeuo pipefail
shopt -s inherit_errexit
umask 027
export PATH=/usr/local/sbin:/sbin:/usr/local/bin:/bin:/usr/sbin:/usr/bin:~/bin
export PS4='+ ${BASH_SOURCE:-}:${LINENO:-}:${FUNCNAME[0]:-}: ';

function usage() { sed -r -n -e "s/__SCRIPT__/$(basename $0)/" -e '/^##/s/^..// p'   $0 ; }

[[ $# -eq 1 && ( $1 == -h || $1 == --help ) ]] && usage && exit 0

[[ $# -gt 1 ]] && >&2 echo "FATAL: incorrect number of args" && usage && exit 1
[[ $# -lt 1 ]] && ref=master || ref="$1"


#git switch my-branch
set -e
git reset --hard "$ref"      # working tree and index now match master
git reset --soft ORIG_HEAD   # move the branch back to its old tip, keeping master's content staged
git commit -m "Reset branch content to $ref"
echo EOF
exit 0
