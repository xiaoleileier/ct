export function hotQuestions(isChinese) {
  const settingsQuestions = window.chatwootSettings?.hotQuestions;
  if (Array.isArray(settingsQuestions) && settingsQuestions.length > 0) {
    return settingsQuestions;
  }
  const channelQuestions = window.chatwootWebChannel?.hotQuestions;
  if (Array.isArray(channelQuestions) && channelQuestions.length > 0) {
    return channelQuestions;
  }
  return isChinese
    ? [
        '节点无法连接排查',
        '客户端配置订阅教程',
        '续费与流量到账查询',
        '转接人工客服',
      ]
    : [
        'Node Connection Troubleshoot',
        'Client Subscription Setup',
        'Renewal & Traffic Balance',
        'Talk to an Agent',
      ];
}
