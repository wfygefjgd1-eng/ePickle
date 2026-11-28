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
          limit: 40,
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
