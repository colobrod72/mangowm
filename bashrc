#
# ~/.bashrc
#

# If not running interactively, don't do anything
[[ $- != *i* ]] && return

# alias ls='ls --color=auto'
# alias grep='grep --color=auto'
# PS1='[\u@\h \W]\$ '

alias i='fastfetch'
alias u='sudo pacman -Syu'
alias c='sudo pacman -Scc'
alias d='sudo pacman -Rdd'
alias s='sudo pacman -Sy'
alias l='ls -la'
alias m='cmus'
alias r='sudo shutdown -r now'
alias p='sudo shutdown -h now'
