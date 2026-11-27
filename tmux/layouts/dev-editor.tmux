# Editor on the left, two shells stacked on the right
new-window -n editor -c "#{pane_current_path}"
split-window -h -l 35% -c "#{pane_current_path}"
split-window -v -c "#{pane_current_path}"
select-pane -t '{left}'
send-keys -t '{left}' 'nvim' Enter
