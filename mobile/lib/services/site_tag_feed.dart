import '../models/video_item.dart';
import 'source_catalog.dart';
import 'generic_site_api.dart';
import 'phub_api.dart';
import 'xvideos_api.dart';
import 'mitao_api.dart';
import 'huangguo_api.dart';

/// Shared category routing used by the directory and its external audit.
class SiteTagFeed {
  SiteTagFeed({
    GenericSiteApi? generic,
    PhubApi? phub,
    XvideosApi? xvideos,
    MitaoApi? mitao,
    HuangGuoApi? huangguo,
  }) : _generic = generic ?? GenericSiteApi(),
       _phub = phub ?? PhubApi(),
       _xvideos = xvideos ?? XvideosApi(),
       _mitao = mitao ?? MitaoApi(),
       _huangguo = huangguo ?? HuangGuoApi();
  final GenericSiteApi _generic;
  final PhubApi _phub;
  final XvideosApi _xvideos;
  final MitaoApi _mitao;
  final HuangGuoApi _huangguo;

  // Official category pages include relevant titles without a literal
  // keyword match. Keep free-text filtering confined to search.
  static const _phCategories = <String, int>{
    'amateur': 3,
    'verified-amateurs': 138,
    'milf': 29,
    'mature': 28,
    'anal': 35,
    'blowjob': 13,
    'creampie': 15,
    'cumshot': 16,
    'ebony': 17,
    'latina': 26,
    'lesbian': 27,
    'cartoon': 86,
    'pov': 41,
    'threesome': 65,
    'orgy': 2,
    'gangbang': 80,
    'squirt': 69,
    'feet': 93,
    'fetish': 18,
    'bondage': 10,
    'big-ass': 4,
    'big-tits': 8,
    'small-tits': 59,
    'blonde': 9,
    'brunette': 11,
    'red-head': 42,
    'russian': 99,
    'indian': 101,
    'japanese': 111,
    'korean': 103,
    'interracial': 25,
    'massage': 78,
    'casting': 90,
    'masturbation': 22,
    'toys': 23,
    'webcam': 61,
    'vintage': 43,
    'public': 24,
    'pissing': 211,
    'cuckold': 242,
    'double-penetration': 72,
    'role-play': 81,
    'romantic': 522,
    'striptease': 33,
    'cosplay': 241,
    'solo-female': 492,
    'fisting': 19,
    'fingering': 592,
    'old-young': 181,
    'step-fantasy': 444,
    'party': 53,
    'euro': 55,
    'bukkake': 14,
    'rough-sex': 67,
    'compilation': 57,
    'hardcore': 21,
  };

  // Some providers return 46–52 rows on a single numbered page. Cropping
  // at 40 silently drops the last rows before the next page is requested.
  static int pageLimit(SiteDef site) =>
      const {'xhamster', 'qinav', 'xnxx', 'tnaflix'}.contains(site.parserId ?? site.id)
      ? 60 : 40;

  Future<List<VideoItem>> fetch(
    SiteDef site,
    SiteTag tag, {
    required int page,
    required Set<String> exclude,
  }) {
    switch (site.parserId ?? site.id) {
      case 'pornhub':
        if (tag.id == 'new') {
          return _phub.fetchNewest(limit: 40, exclude: exclude);
        }
        if (tag.id == 'hot' || tag.id == 'popular' || tag.id == 'best') {
          return _phub.fetchRecommend(limit: 40, exclude: exclude);
        }
        if (tag.id == 'asian') {
          return _phub.fetchAsian(limit: 40, exclude: exclude);
        }
        final category = _phCategories[tag.id];
        if (category != null) {
          return _phub.fetchCategory(category, page: page, exclude: exclude);
        }
        return _phub.search(_queryForTag(tag.id), page: page);
      case 'xvideos':
        if (tag.id == 'hot' || tag.id == 'popular' || tag.id == 'best') {
          return _xvideos.fetchFeed(limit: 40, exclude: exclude);
        }
        return _xvideos.search(_queryForTag(tag.id), page: page);
      case 'mitao':
        if (tag.id == 'hot' || tag.id == 'popular' || tag.id == 'best') {
          return _mitao.fetchZhong(limit: 40, exclude: exclude);
        }
        return _mitao.search(_queryForTag(tag.id), page: page);
      case 'huangguo':
        return _huangguo.fetchFeed(
          tagId: tag.id,
          page: page,
          limit: 40,
          exclude: exclude,
        );
      default:
        return _generic.fetchFeed(
          site,
          tagId: tag.id,
          page: page,
          limit: pageLimit(site),
          exclude: exclude,
        );
    }
  }

  String _queryForTag(String id) => switch (id) {
    'new' => 'new',
    'asian' => 'asian',
    'amateur' => 'amateur',
    'couples' => 'couple',
    'mature' => 'mature',
    'japanese' => 'japanese',
    'chinese' => 'chinese',
    'korean' => 'korean',
    'cosplay' => 'cosplay',
    'massage' => 'massage',
    'office' => 'office',
    'uniform' => 'uniform',
    'story' => 'story',
    'short' => 'short',
    'long' => 'long',
    'hd' => 'HD',
    'big-ass' => 'big ass',
    'big-tits' => 'big tits',
    'big-dick' => 'big dick',
    'small-tits' => 'small tits',
    'red-head' => 'redhead',
    'step-fantasy' => 'step fantasy',
    'old-young' => 'old and young',
    'rough-sex' => 'rough sex',
    'solo-female' => 'solo female',
    'solo-male' => 'solo male',
    'pussy-licking' => 'pussy licking',
    'behind-the-scenes' => 'behind the scenes',
    'role-play' => 'role play',
    'cum-in-mouth' => 'cum in mouth',
    'facial' => 'facial',
    'handjob' => 'handjob',
    'blowjob' => 'blowjob',
    'footjob' => 'footjob',
    'creampie' => 'creampie',
    'anal' => 'anal',
    'lesbian' => 'lesbian',
    'hentai' => 'hentai',
    'milf' => 'milf',
    'ebony' => 'ebony',
    'latina' => 'latina',
    'indian' => 'indian',
    'russian' => 'russian',
    'french' => 'french',
    'german' => 'german',
    'italian' => 'italian',
    'brazilian' => 'brazilian',
    'thai' => 'thai',
    'vietnamese' => 'vietnamese',
    'filipina' => 'filipina',
    'teens' => 'teens',
    'teen' => 'teen',
    'bbw' => 'bbw',
    'chubby' => 'chubby',
    'pov' => 'pov',
    'threesome' => 'threesome',
    'gangbang' => 'gangbang',
    'squirt' => 'squirt',
    'fetish' => 'fetish',
    'bondage' => 'bondage',
    'bdsm' => 'bdsm',
    'tattoo' => 'tattoo',
    'vr' => 'vr',
    'webcam' => 'webcam',
    'vintage' => 'vintage',
    'public' => 'public',
    'orgy' => 'orgy',
    'toys' => 'toys',
    'striptease' => 'striptease',
    'transgender' => 'transgender',
    'interracial' => 'interracial',
    'bukkake' => 'bukkake',
    'cuckold' => 'cuckold',
    'compilation' => 'compilation',
    'casting' => 'casting',
    'celebrity' => 'celebrity',
    'pornstar' => 'pornstar',
    'petite' => 'petite',
    'blonde' => 'blonde',
    'brunette' => 'brunette',
    'redhead' => 'redhead',
    'funny' => 'funny',
    'reality' => 'reality',
    'party' => 'party',
    'school' => 'school',
    'hospital' => 'hospital',
    'nurse' => 'nurse',
    'teacher' => 'teacher',
    'doctor' => 'doctor',
    'pregnant' => 'pregnant',
    'hairy' => 'hairy',
    'shaven' => 'shaven',
    'feet' => 'feet',
    'foot-fetish' => 'foot fetish',
    'smoking' => 'smoking',
    'stockings' => 'stockings',
    'lingerie' => 'lingerie',
    'latex' => 'latex',
    'masturbation' => 'masturbation',
    'solo' => 'solo',
    'group' => 'group',
    'group-sex' => 'group sex',
    'double-penetration' => 'double penetration',
    'fisting' => 'fisting',
    'deepthroat' => 'deep throat',
    'deep-throat' => 'deep throat',
    'verified-amateurs' => 'verified amateurs',
    'uncensored-hentai' => 'uncensored hentai',
    'euro' => 'european',
    'pissing' => 'pissing',
    'golden-shower' => 'golden shower',
    'gang-bang' => 'gang bang',
    'milf-lesbian' => 'milf lesbian',
    'asian-lesbian' => 'asian lesbian',
    'anal-lesbian' => 'anal lesbian',
    'granny' => 'granny',
    'cougar' => 'cougar',
    'older-woman' => 'older woman',
    'mother-daughter' => 'mother and daughter',
    'sister' => 'sister',
    'family' => 'family',
    'incest' => 'incest',
    'stepmom' => 'stepmom',
    'stepfather' => 'stepfather',
    'cartoon' => 'cartoon',
    '3d' => '3d',
    'animated' => 'animated',
    'game' => 'game',
    'celebrities' => 'celebrities',
    _ => id,
  };
}
