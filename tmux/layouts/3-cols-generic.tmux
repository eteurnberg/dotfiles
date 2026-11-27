# Three equal columns
new-window -n 3col -c "#{pane_current_path}"
split-window -h -c "#{pane_current_path}"
split-window -h -c "#{pane_current_path}"
select-layout even-horizontal
select-pane -t '{left}'
