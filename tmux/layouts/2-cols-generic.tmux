# Two equal columns
new-window -n 2col -c "#{pane_current_path}"
split-window -h -c "#{pane_current_path}"
select-pane -t '{left}'
