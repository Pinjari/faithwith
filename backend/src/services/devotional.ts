// Scripture text is public-domain BSB. Reflections and prompts are editorial.
const entries = [
  {
    reference: 'Psalm 23:1', excerpt: 'The LORD is my shepherd; I shall not want.',
    en: ['This psalm pictures God as a shepherd who cares for his flock. Take a moment to name one need you can bring to him today.', 'Where could I ask God for guidance today?'],
    es: ['Este salmo presenta a Dios como un pastor que cuida de su rebaño. Tómate un momento para nombrar una necesidad que puedas presentarle hoy.', '¿En qué puedo pedirle a Dios su guía hoy?'],
    pt: ['Este salmo apresenta Deus como um pastor que cuida de seu rebanho. Reserve um momento para nomear uma necessidade que você pode levar a ele hoje.', 'Em que posso pedir a orientação de Deus hoje?'],
    fr: ['Ce psaume présente Dieu comme un berger qui prend soin de son troupeau. Prends un moment pour nommer un besoin que tu peux lui confier aujourd’hui.', 'Pour quoi puis-je demander à Dieu de me guider aujourd’hui ?'],
    tl: ['Inilalarawan ng salmong ito ang Diyos bilang pastol na nag-aalaga sa kaniyang kawan. Maglaan ng sandali para tukuyin ang isang pangangailangang maihaharap mo sa kaniya ngayon.', 'Saan ako maaaring humingi ng gabay sa Diyos ngayon?'],
    hi: ['यह भजन परमेश्वर को अपने झुंड की देखभाल करने वाले चरवाहे के रूप में दिखाता है। आज अपनी एक ज़रूरत पहचानें जिसे आप उसके सामने रख सकते हैं।', 'आज मैं किस बात में परमेश्वर से मार्गदर्शन माँग सकता हूँ?'],
  },
  {
    reference: 'Psalm 46:1', excerpt: 'God is our refuge and strength, an ever-present help in times of trouble.',
    en: ['This psalm names trouble honestly and points to God as a refuge within it. Think of someone who could help you carry what feels heavy today.', 'What would seeking refuge look like in my situation?'],
    es: ['Este salmo reconoce la dificultad y señala a Dios como refugio en medio de ella. Piensa en alguien que pueda ayudarte a llevar lo que hoy te pesa.', '¿Cómo podría buscar refugio en mi situación?'],
    pt: ['Este salmo reconhece a dificuldade e aponta para Deus como refúgio em meio a ela. Pense em alguém que possa ajudar você a carregar o que pesa hoje.', 'Como posso buscar refúgio na minha situação?'],
    fr: ['Ce psaume reconnaît la difficulté et présente Dieu comme un refuge au milieu d’elle. Pense à quelqu’un qui pourrait t’aider à porter ce qui te pèse aujourd’hui.', 'Que pourrait vouloir dire chercher refuge dans ma situation ?'],
    tl: ['Kinikilala ng salmong ito ang hirap at itinuturo ang Diyos bilang kanlungan sa gitna nito. Isipin kung sino ang maaaring tumulong sa iyong dalhin ang mabigat ngayon.', 'Ano ang maaaring hitsura ng paghahanap ng kanlungan sa sitwasyon ko?'],
    hi: ['यह भजन कठिनाई को स्वीकार करता है और उसके बीच परमेश्वर को शरण के रूप में दिखाता है। सोचें कि आज आपके बोझ को बाँटने में कौन मदद कर सकता है।', 'अपनी परिस्थिति में शरण ढूँढ़ना कैसा हो सकता है?'],
  },
  {
    reference: 'Psalm 119:105', excerpt: 'Your word is a lamp to my feet and a light to my path.',
    en: ['A lamp gives enough light to take the next step. As you read today, consider one small action you can take with care.', 'What next step does this verse invite me to consider?'],
    es: ['Una lámpara da luz suficiente para dar el siguiente paso. Al leer hoy, piensa en una pequeña acción que puedas realizar con cuidado.', '¿Qué paso me invita a considerar este versículo?'],
    pt: ['Uma lâmpada oferece luz suficiente para dar o próximo passo. Ao ler hoje, pense em uma pequena ação que você possa realizar com cuidado.', 'Que próximo passo este versículo me convida a considerar?'],
    fr: ['Une lampe donne assez de lumière pour faire le pas suivant. En lisant aujourd’hui, pense à une petite action que tu peux accomplir avec soin.', 'Quel prochain pas ce verset m’invite-t-il à envisager ?'],
    tl: ['Ang ilawan ay nagbibigay ng sapat na liwanag para sa susunod na hakbang. Habang nagbabasa ngayon, isipin ang isang maliit na bagay na magagawa mo nang may pag-iingat.', 'Anong susunod na hakbang ang inaanyayahan akong pag-isipan ng talatang ito?'],
    hi: ['एक दीपक अगला कदम उठाने के लिए पर्याप्त रोशनी देता है। आज पढ़ते समय एक छोटे काम पर विचार करें जिसे आप ध्यान से कर सकते हैं।', 'यह पद मुझे किस अगले कदम पर विचार करने के लिए बुलाता है?'],
  },
];

export function dailyDevotional(now: Date, language: string) {
  const day = Math.floor(now.getTime() / 86_400_000);
  const entry = entries[((day % entries.length) + entries.length) % entries.length];
  const primary = language.toLowerCase().split('-', 1)[0];
  const resolved = primary === 'fil' ? 'tl' : primary;
  const lang = resolved === 'es' || resolved === 'pt' || resolved === 'fr' || resolved === 'tl' || resolved === 'hi'
    ? resolved : 'en';
  const [reflection, conversationStarter] = entry[lang];
  return {
    date: now.toISOString().slice(0, 10), language: lang,
    verse: { reference: entry.reference, excerpt: entry.excerpt, translation: 'BSB', language: 'en' },
    reflection, conversationStarter,
  };
}
