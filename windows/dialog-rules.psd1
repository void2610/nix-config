# ダイアログ番人 (tasks/dialog-watcher.ps1) の規則。
# Match は「タイトル + 本文」に当てる正規表現、Button は押すボタン名に当てる正規表現 (誤爆を防ぐため ^ と $ で全体一致にする)。
# 規則に当たらなかったダイアログは %USERPROFILE%\.local\state\winhost\logs\dialog-watcher.log に本文とボタン名を記録するので、
# 実物の文言を見てここに規則を足す。Unity ID のサインインや二要素認証は自動化の対象外で、規則に入れない
@{
  # 監視するプロセス。CI のバッチ実行はダイアログを出さないので Editor と Hub だけ見る
  ProcessNames = @('Unity', 'Unity Hub')

  Rules = @(
    # コンパイルエラーがあると Safe Mode を勧められる。Safe Mode では uloop のパッケージも止まり Worker が直せなくなるので無視して開く
    @{ Name = 'SafeMode'; Match = 'Safe Mode'; Button = '^Ignore$' }
    # プロジェクトの版と Editor の版が違うときの確認。版は host.psd1 で固定しているので続行する
    @{ Name = 'NonMatchingEditor'; Match = 'Non-Matching Editor|different version of the Editor|Change Editor version'; Button = '^Continue$' }
    # 古い API を使うスクリプトの自動更新の確認。変更は git で戻せるので進める
    @{ Name = 'ApiUpdater'; Match = 'API Update Required|Script Updating Consent'; Button = '^I Made a Backup\. Go Ahead!$' }
  )
}
