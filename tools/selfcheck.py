import os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, 'src')
files = sorted(f for f in os.listdir(SRC) if f.endswith(('.m', '.h')))
assert files, 'no source files'

bad = ['jailbreak', 'JailBreak', 'Cydia', 'Substrate', '%hook', 'MSHook', 'HBLog']
needles = ['AsyncOnAddMsg:MsgWrap:', 'AddMsg:MsgWrap:',            'ChatRoomInfoViewController', 'WeixinContactInfoAssist', 'WCPluginsMgr',
           'registerControllerWithTitle:version:controller:',
           'switchCellForSel:target:title:on:', 'reloadProfileTableData', 'm_tableViewInfo',
           'WCTableViewSectionManager', 'sectionInfoDefaut', 'WCTableViewCellManager',
           'getAllSections', 'waToggleAIAssistant:', 'm_chatRoomContact',
           'UISheetPresentationController', 'keyboardLayoutGuide',
           'UIAccessibilityIsReduceMotionEnabled', 'UIFontMetrics',
           'chat/completions', 'constructor', 'WADiagLog', 'whitelistMode',
           'AI 助手', 'API Key', '人设', '聊天总结', '测试 API 连通性', '启用 AI 助手',
           '自动回复生效范围', '查看诊断日志', 'BaseMsgContentViewController', 'WAChatBarButton', '聊天页 AI 按钮切换', '自动回复默认关闭',
           'WAFriendVault', 'rebuildMainSessions',
           'updateMainSessionList', 'TopSessionByName:', '聊天详情注入结果',
           '密友与隐藏会话', '隐藏当前聊天', '恢复全部隐藏会话', '密友功能设置', '开启密友', '选择朋友', '选择群聊', '位好友', '个群聊', '解锁密码', '请牢记密码', '忘记无法找回', 'getContactList:contactType:', 'getContactList:contactType:needLoadExt:', 'getContactListByTypeExt:listType:', '密友·跳过 CContactMgr', 'getContactDisplayName', 'getContactByName:', 'CContactMgr', 'WAFriendVaultViewController', 'WAContactPickerViewController', '密友·读取好友列表', '密友·密友列表已更新', '密友·选择器打开', 'WAChatSessionViewController', '当前聊天设置', '自动回复当前聊天', '立即向当前聊天发起话题', '已记录的消息条数', '将当前聊天设为密友',
           '人设选择', '记忆与拟人', '主动聊天', '长回复分行发送', '学习我的说话风格',
           '内置回复人设', '文件传输助手测试', 'WAMemory', 'FormTextMsg:withText:',
           'isStageDirectionText:', 'stripStageDirections:', 'sanitizeWeChatEmojiCodes:', '已清理括号表情/非微信表情',
           'currentTraitId', 'perSessionTrait', 'isTraitId:', 'sessionTraitId:', 'setSessionTraitId:', 'fileHelperCaptured', '跳过自发副本', 'selfAsUser', 'WAIsFileHelperSession', '禁止原样复述对方的话', '当前人物性格：', '人物性格切换', '可与上方人设同时生效', '不使用人物性格', '当前聊天人物性格切换', '禁止用括号写表情', '禁止用括号写神态', '想带点情绪只用微信自带表情代码', '（坏笑）', '（叹气）', '傲娇嘴硬', '阳光开朗', '古灵精怪', '毒舌吐槽', '佛系淡定', '钢铁直男', '老干部', '文艺青年', '中二少年', '社恐患者', '暴躁老哥', '小作精', '机灵鬼', '成熟大叔', 't_tsundere', 't_uncle', '嘴硬心软，口是心非地关心你。', '都行、随缘、没关系，淡定通透。',
           '主动发起话题', 'triggerProactiveForSession:', 'completeWithSystemPrompt:', '补拉本机历史已禁用', '模型返回内容为空',
           '多条气泡', '风格学习完成', 'realImagePathFromWrap:', 'realVideoPathFromWrap:', '尚未落盘', '缩略图数据无法解码',
           'anthropic-version', '刚写入磁盘', '图片解码失败', '多模态路由: Anthropic', '折叠重复的旧回复', '绝对不要复读自己之前说过的话或句式', '不要只做看图描述', '推断对方发这张图的目的', '推断对方发这段视频的目的', '最后提醒·按这个执行', '严禁这些 AI 腔', '微信聊天口吻', '回复长度治理', '你最近已经说过的原话', '严禁假装发图/发文件', 'shortenReply:', 'isEmojiSequence:', 'MainSessionMgr', 'MMNewSessionMgr', 'favoriteTopTarget', 'clearFavoriteTop', 'canShowInMainFrame:', 'UntopSessionByName:', '记住最近聊天会话', '当前聊天探测', 'WeChatAI.lastChatSession', '还没有进入过聊天', '密友·已 hook MainSessionMgr', '密友·取消置顶', '密友·已刷新会话列表', 'WAConceal', 'motionEnded:withEvent:', 'UITextFieldTextDidChangeNotification', 'addNotificationRequest:withCompletionHandler:', 'evaluatePolicy:localizedReason:reply:', 'LAContext', '伪装设置', '手势与触发', '完全拦截', '伪装提醒', '原生提醒', '微信离开前台', 'Face ID', '密友消息', '临时解锁', '密友·已刷新通讯录视图', '密友·已记录通讯录数据逻辑', 'updateMainSessionListNotify:', 'initWithScene:delegate:sort:extendChatRoom:', 'ContactsDataLogic', 'isConcealed', 'reloadContacts', 'onTextFieldChanged:', 'FTSHomeViewController', 'FTSDetailResultViewController', 'searchBarText', 'UITextViewTextDidChangeNotification', 'UISearchBarTextDidChangeNotification', '密友·已 hook 搜索文本回调', '密友·搜索输入与密码长度一致但不匹配', '密友·已记录通讯录数据逻辑(reloadContacts', 'sendEvent:', 'setSessionPersonaId:', 'sessionPersonaId:', 'WAChatPersonaPickerViewController', '当前聊天人设切换', '跟随全局', '[表情]', '忽略未处理消息类型', '密友·检测到标题三击', '密友·已 hook UIApplication sendEvent', 'jumpToHomeChatList', '密友·已跳转到微信首页聊天列表', '密友·收到运动事件', '密友·跳转首页: root=', '密友·跳转首页异常', 'WACallGuard', 'handleInvitationInfo:withTalkingRoomID:talkingRoomKey:', 'acceptInvitationWithInfo:', 'handleCancelMonoMsgWithRoomID:roomKey:fromUserName:', 'vaultCallHangupEnabled', 'vaultCallAutoReplyEnabled', 'vaultCallReplyText', '密友·收到来电邀请', '密友·来电命中密友', '密友·已自动挂断来电', '密友·已发送挂断自动回复', '密友·挂断自动回复已安排', '密友·已 hook 来电自动挂断', 'WACallHandleInviteIMP', '密友·未找到 Voip 通话类', '通话与挂断', '自动挂断音视频来电', '延时挂断', '自动回复延时', '挂断后自动回复', '挂断回复内容', 'WAUnreadGuard', 'setTabBarBadgeValue:forIndex:', 'setApplicationIconBadgeNumber:', 'setBadgeCount:withCompletionHandler:', 'UNUserNotificationCenter', 'MMTabBarController', 'NewMainTabBarViewController', '密友·已隐藏 Tab 角标', '密友·已隐藏应用图标角标', '密友·已隐藏通知中心角标', '密友·已 hook Tab 角标', '密友·已 hook 应用图标角标', '密友·已 hook 通知中心角标', '密友·通话入口[', '密友·已静默拒绝来电', '密友·静默拒绝失败', '密友·已拦截通话推送通知', '密友·已拦截通话通知(CallKit)', '密友·已拦截通话本地推送', '密友·通知未匹配(疑似通话通知)', 'VOIPMessageMgr', 'handleInviteMonoMsg:', 'startVoipViewByVoipMonoMsg:', 'onMonoServiceMsgHandleWithMsg:', 'VoIPPushKitNotifyService', 'VoipCXMgr', 'MMLocalNotificationMgr', 'showPushWithMessageWrap:identifier:fireDate:isFromVoipPush:shouldSilent:', 'callHangupV2', 'callAutoReplyV2', 'Reject:withRoomId:andKey:isilink:', 'VoipUIManager', 'MonoServiceMsgMgr', 'processInviteMsg:', 'showLocalNotificationWithMsg:repeatVibration:silently:', 'showLocalNotificationWithMsg:repeatVibration:', 'openAudioWindowWithContext:', 'openVideoWindowWithContext:', 'closeByCancellationWithMonoMsg:', '密友·来电窗口[', '密友·来电窗口命中密友', '立即静默拒绝', '密友·立即拒绝未成功，将于', '密友·挂断自动回复跳过(15 秒内已安排过)', '密友·已拦截VoIP本地通知', '密友·来电参数[PushKit]', '密友·来电参数[CallKit]', '密友·来电参数[VoIPPush通知]', '密友·来电参数[VoIPPush消息]', '密友·来电参数[PushKit推送]', '密友·来电参数[PushKit内容]', '密友·已拦截VoIP推送通知(MMLocalNotificationMgr)', '密友·已拦截VoIP推送消息(VOIPMessageMgr)', '密友·通话本地推送放行', '密友·通话类通知按密友来电策略处理', '密友·已关闭来电界面', '密友·静默拒绝未成功', '密友·已 hook MonoServiceMsgMgr', '密友·已 hook VoipUIManager openAudioWindowWithContext:', '密友·已 hook VoipUIManager openVideoWindowWithContext:', '密友·已 hook VoipUIManager openWindowWithContext:', '密友·已 hook VOIPMessageMgr onReceiveVoIPPushInfo:', '密友·已 hook MMLocalNotificationMgr onReceiveVoIPPushInfo:', '密友·已 hook VoIPPushService pushRegistry:', '密友·已 hook VoIPPushKitNotifyService handleVoIPPushInfoContent:', 'onReceiveVoIPPushInfo:', 'openWindowWithContext:', 'handleVoIPPushInfoContent:', 'pushRegistry:didReceiveIncomingPushWithPayload:forType:withCompletionHandler:', '密友·未找到 MonoServiceMsgMgr', '密友·未找到 VoipUIManager（来电窗口兜底不可用）', 'WACallOpenWindowBoolIMP', 'checkAndOpenVoipCallerViewByCallKit', 'openVoipCallerViewByCallKitWithContact:', 'displayViopCard', '密友·通话界面方法[', '密友·已 hook VoipUIManager checkAndOpenVoipCallerViewByCallKit', '密友·已 hook VoipUIManager openVoipCallerViewByCallKitWithContact:', '密友·已 hook VoipUIManager displayViopCard', '密友·跳过 VoipUIManager checkAndOpenVoipCallerViewByCallKit', '密友·跳过 VoipUIManager openVoipCallerViewByCallKitWithContact:', '密友·跳过 VoipUIManager displayViopCard', 'WACallWillPresentNotifIMP', 'getDeliveredNotificationsWithCompletionHandler:', 'removeDeliveredNotificationsWithIdentifiers:', 'willPresentNotification:withCompletionHandler:', '密友·已投递通知巡检[', '密友·已投递通知[', '密友·已移除通话类已投递通知', '密友·已投递通知巡检异常', '密友·前台通知[', '密友·已拦截前台通知(', '密友·前台通知处理异常', '密友·已 hook 前台通知展示回调', '密友·未找到 前台通知展示回调', '密友·通知未匹配(近期有密友来电)', 'WACallTextMentionsHidden', 'userNotificationCenter:willPresentNotification:withCompletionHandler:', 'userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:', 'application:didReceiveRemoteNotification:fetchCompletionHandler:', '密友·点击通知', '密友·收到远程推送', '密友·已 hook 点击通知回调', '密友·已 hook 远程推送回调', '密友·通知回调安装异常', '密友·未找到 前台通知展示回调（未安装）', 'WACallInstallNotifDelegateHooks', '密友·Monoservice消息[processMsg]', '密友·Monoservice消息[processCancelMsg]', '密友·通话消息[VOIPMessageMgr.OnAddMsg]', 'WACallMsgOnAddMsgWrapIMP', 'WACallMonoProcessMsgIMP', 'WACallMonoProcessCancelIMP', '密友·已 hook VOIPMessageMgr OnAddMsg:MsgWrap:', '密友·跳过 VOIPMessageMgr OnAddMsg:MsgWrap:', '密友·VOIPMessageMgr 无 OnAddMsg:MsgWrap:', '密友·已 hook MonoServiceMsgMgr processMsg:', '密友·已 hook MonoServiceMsgMgr processCancelMsg:', '密友·跳过 MonoServiceMsgMgr processMsg:', '密友·跳过 MonoServiceMsgMgr processCancelMsg:', 'WACallProbeText', 'WACallShouldDropLocalNotifText', '密友·已拦截本地通知(', '密友·本地通知放行(', '密友·本地通知处理异常(showInfo):', '密友·本地通知处理异常(show):', '密友·已 hook MMLocalNotificationMgr OnShowPush:isAlwaysShow:', '密友·跳过 MMLocalNotificationMgr OnShowPush:isAlwaysShow:', '密友·MMLocalNotificationMgr 无 OnShowPush:isAlwaysShow:', '密友·已 hook MMLocalNotificationUtil showLocalNotificationWithInfo:', '密友·跳过 MMLocalNotificationUtil showLocalNotificationWithInfo:', '密友·已 hook MMLocalNotificationUtil showLocalNotificationWithIdentifier:...', '密友·跳过 MMLocalNotificationUtil showLocalNotificationWithIdentifier:...', '密友·未找到 MMLocalNotificationUtil（本地通知兜底不可用）', 'showLocalNotificationWithInfo:', 'showLocalNotificationWithIdentifier:category:title:body:soundName:badge:userInfo:date:threadIdentifier:fromUserName:showHeadImage:customHeadImage:', 'OnShowPush:isAlwaysShow:', '密友·本地推送[4参]:', '密友·本地推送入口[OnShowPush]:', '密友·本地推送入口处理异常:']

all_text = ''
problems = []
for f in files:
    p = os.path.join(SRC, f)
    s = open(p, 'r', encoding='utf-8').read()
    all_text += s + '\n'
    for w in bad:
        if w in s: problems.append('%s: forbidden %s' % (f, w))
    for ch, op, cl in [('{}', '{', '}'), ('()', '(', ')'), ('[]', '[', ']')]:
        # strip strings/comments roughly
        clean = re.sub(r'//[^\n]*|/\*[\s\S]*?\*/|@?"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'', '', s)
        if clean.count(op) != clean.count(cl):
            problems.append('%s: unbalanced %s (%d vs %d)' % (f, ch, clean.count(op), clean.count(cl)))
    for imp in re.findall(r'#import\s+"([^"]+)"', s):
        if not os.path.exists(os.path.join(SRC, imp)):
            problems.append('%s: missing import %s' % (f, imp))

for n in needles:
    if n not in all_text: problems.append('missing target: %s' % n)

mk = open(os.path.join(ROOT, 'Makefile'), encoding='utf-8').read()
assert 'WeChatAI_FILES = $(wildcard src/*.m)' in mk, 'Makefile must compile pure .m only'
assert '@rpath/WeChatAI.dylib' in mk, 'Makefile install name missing'

if problems:
    print('SELFCHECK FAILED:')
    for p in problems: print('  -', p)
    sys.exit(1)
print('selfcheck: %d files, %d targets, ALL PASS' % (len(files), len(needles)))
