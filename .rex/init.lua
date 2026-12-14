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

-- pi + プロンプト + herdr-file-viewer の3ペイン構成 (hunk_layout) 用
local terminal = "com.superlogical.terminal"

-- 指定ブロックを含むタブ (rex の window) のタイル内ブロック数を返す
local function count_tab_blocks(view, block_id)
	for _, win in ipairs(view.windows or {}) do
		local count, found = 0, false
		for _, layer in ipairs(win.layers or {}) do
			if layer.kind == "tiled" then
				for _, b in ipairs(layer.blocks or {}) do
					count = count + 1
					if b.block_id == block_id then found = true end
				end
			end
		end
		if found then return count end
	end
	return 0
end

-- pwd の file://host/path 形式からローカルパスを取り出す (%XX はデコードする)
local function local_path(url)
	local path = url:match("^file://[^/]*(/.*)$")
	if not path then return nil end
	return (path:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

-- prefix (ctrl+b) + shift+h で現在のタブを左上にpi、左下にプロンプト、右にherdr-file-viewerの構成にする
-- (ペインが1つのタブでのみ動作する)
rex.action({
	name = "hunk_layout",
	title = "pi + プロンプト + herdr-file-viewer の3ペイン構成",
	run = function(ctx)
		local sid, pi = ctx.session_id, ctx.block_id
		-- pi を広めに取るため、上側 (pi) に 6 割を割り当てる
		-- (Rex.app の Autobalance Splits が有効だと 0.5 に戻されるため、無効にしておく)
		local pi_ratio = 0.6
		local view, err = rex.session.view({})
		if not view then error(err, 0) end
		if count_tab_blocks(view, pi) ~= 1 then error("ペインが1つのタブでのみ実行できます", 0) end

		-- 現在のペインの作業ディレクトリを新しいペインに引き継ぐ (取れなければホーム)
		local pwd = rex.block.call(terminal, "pwd", { block_id = pi })
		local cwd = pwd and pwd.pwd and local_path(pwd.pwd) or nil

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
			if not id then return nil, split_err or "ペインを作成できませんでした" end
			return id
		end

		-- 右側に herdr-file-viewer 用ペイン、左側の下にプロンプト用ペインを作る
		local viewer, viewer_err = split("horizontal", shell("herdr-file-viewer\r"))
		if not viewer then error(viewer_err, 0) end
		local prompt, prompt_err = split("vertical", shell(), pi_ratio)
		if not prompt then
			-- 中途半端な構成を残さないよう herdr-file-viewer 用ペインを閉じる
			rex.call("block.close", { session_id = sid, block_id = viewer })
			error(prompt_err, 0)
		end

		local _, write_err = rex.block.call(terminal, "write", { block_id = pi, data = "pi\r" })
		if write_err then error(write_err, 0) end
		-- フォーカスは左上 (pi)
		rex.session.focus_block({ block_id = pi })
	end,
})
rex.bind("ctrl+b>shift+h", "hunk_layout")
