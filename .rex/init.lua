-- タブ操作
-- 新規タブ作成
rex.bind("alt+n", "client.tab.new")
-- macOS のウィンドウ切り替え (cmd+` / cmd+shift+`) または cmd+option+上下でタブを循環
-- アプリ組み込みの cmd+option+矢印 (ペイン移動) を外す
-- 上下は残すと、タブが1つのときに下の組み込みへ抜けてペインが移動してしまう
rex.unbind("alt+cmd+up")
rex.unbind("alt+cmd+down")
rex.unbind("alt+cmd+left")
rex.unbind("alt+cmd+right")
rex.bind("cmd+`", "client.tab.next")
rex.bind("alt+cmd+down", "client.tab.next")
rex.bind("shift+cmd+`", "client.tab.previous")
rex.bind("alt+cmd+up", "client.tab.previous")
-- prefix (ctrl+b) + X でタブを閉じる
rex.bind("ctrl+b>shift+x", "client.tab.close")

-- ペイン移動
-- option+hjkl は単純なペイン移動
rex.bind("alt+h", "pane.focus.left")
rex.bind("alt+j", "pane.focus.down")
rex.bind("alt+k", "pane.focus.up")
rex.bind("alt+l", "pane.focus.right")

-- option+矢印キーでもペイン移動
rex.bind("alt+left", "pane.focus.left")
rex.bind("alt+down", "pane.focus.down")
rex.bind("alt+up", "pane.focus.up")
rex.bind("alt+right", "pane.focus.right")

-- pi + プロンプト + hunk の3ペイン構成 (hunk_layout) と herdr-file-viewer のフロート表示用
local terminal = "com.superlogical.terminal"

-- 指定ブロックを含むタブ (rex の window) を返す
local function find_tab(view, block_id)
	for _, win in ipairs(view.windows or {}) do
		for _, layer in ipairs(win.layers or {}) do
			for _, b in ipairs(layer.blocks or {}) do
				if b.block_id == block_id then
					return win
				end
			end
		end
	end
	return nil
end

-- タブのタイル内ブロック数を返す
local function count_tiled_blocks(win)
	local count = 0
	for _, layer in ipairs(win and win.layers or {}) do
		if layer.kind == "tiled" then
			count = count + #(layer.blocks or {})
		end
	end
	return count
end

-- pwd の file://host/path 形式からローカルパスを取り出す (%XX はデコードする)
local function local_path(url)
	local path = url:match("^file://[^/]*(/.*)$")
	if not path then
		return nil
	end
	return (path:gsub("%%(%x%x)", function(h)
		return string.char(tonumber(h, 16))
	end))
end

-- ブロックの作業ディレクトリ (取れなければ nil) を返す
local function block_cwd(block_id)
	local pwd = rex.block.call(terminal, "pwd", { block_id = block_id })
	return pwd and pwd.pwd and local_path(pwd.pwd) or nil
end

-- prefix (ctrl+b) + shift+h で現在のタブを左上にpi、左下にプロンプト、右にhunkの構成にする
-- (ペインが1つのタブでのみ動作する)
rex.action({
	name = "hunk_layout",
	title = "pi + プロンプト + hunk の3ペイン構成",
	run = function(ctx)
		local sid, pi = ctx.session_id, ctx.block_id
		-- pi を広めに取るため、上側 (pi) に 6 割を割り当てる
		-- (Rex.app の Autobalance Splits が有効だと 0.5 に戻されるため、無効にしておく)
		local pi_ratio = 0.6
		local view, err = rex.session.view({})
		if not view then
			error(err, 0)
		end
		if count_tiled_blocks(find_tab(view, pi)) ~= 1 then
			error("ペインが1つのタブでのみ実行できます", 0)
		end

		-- 現在のペインの作業ディレクトリを新しいペインに引き継ぐ (取れなければホーム)
		local cwd = block_cwd(pi)

		-- input を指定すると、シェルの起動後にそのコマンドを入力する
		local function shell(input)
			return rex.layout.block({
				flavor = terminal .. ".shell",
				options = { cwd = cwd, initial_input = input },
			})
		end
		-- ratio は before 側 (左/上) が占める割合 (省略時は 0.5)
		local function split(direction, layout, ratio)
			local res, split_err = rex.session.new_split({
				anchor_id = pi,
				direction = direction,
				side = "after",
				layout = layout,
				ratio = ratio,
			})
			local id = res and res.block_ids and res.block_ids[1]
			if not id then
				return nil, split_err or "ペインを作成できませんでした"
			end
			return id
		end

		-- 右側に hunk 用ペイン、左側の下にプロンプト用ペインを作る
		local hunk, hunk_err = split("horizontal", shell("hunk diff\r"))
		if not hunk then
			error(hunk_err, 0)
		end
		local prompt, prompt_err = split("vertical", shell(), pi_ratio)
		if not prompt then
			-- 中途半端な構成を残さないよう hunk 用ペインを閉じる
			rex.call("block.close", { session_id = sid, block_id = hunk })
			error(prompt_err, 0)
		end

		local _, write_err = rex.block.call(terminal, "write", { block_id = pi, data = "pi\r" })
		if write_err then
			error(write_err, 0)
		end
		-- フォーカスは左上 (pi)
		rex.session.focus_block({ block_id = pi })
	end,
})
rex.bind("ctrl+b>shift+h", "hunk_layout")

-- prefix (ctrl+b) + shift+f で herdr-file-viewer をフロート表示する
-- (表示中なら閉じる。herdr-file-viewer を終了してもフロートは閉じる)
local file_viewer_label = "herdr-file-viewer"
rex.action({
	name = "file_viewer_float",
	title = "herdr-file-viewer をフロート表示",
	run = function(ctx)
		local sid = ctx.session_id
		local view, err = rex.session.view({})
		if not view then
			error(err, 0)
		end
		local win = find_tab(view, ctx.block_id)
		if not win then
			error("現在のタブが見つかりません", 0)
		end

		-- 表示中のフロートがあれば閉じる
		for _, layer in ipairs(win.layers or {}) do
			if layer.kind == "floating" then
				for _, b in ipairs(layer.blocks or {}) do
					if b.label == file_viewer_label then
						rex.call("session.close_layer", { session_id = sid, layer_id = layer.layer_id })
						return
					end
				end
			end
		end

		local _, layer_err = rex.session.new_layer({
			window_id = win.window_id,
			bounds = { 0.05, 0.05, 0.9, 0.9 },
			focus = true,
			layout = rex.layout.block({
				flavor = terminal .. ".shell",
				label = file_viewer_label,
				options = { cwd = block_cwd(ctx.block_id), command = { "herdr-file-viewer" } },
			}),
		})
		if layer_err then
			error(layer_err, 0)
		end
	end,
})
rex.bind("ctrl+b>shift+f", "file_viewer_float")
